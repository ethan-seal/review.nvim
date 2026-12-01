-- The review's comments. The plugin owns them here, apart from any quickfix
-- or location list, so other tools that fill those (LSP references, grep)
-- can't clobber the review. The source of truth is an append-only event
-- journal (events/, numbered segments, see docs/journal.md and log.lua):
-- every change is appended as an event, and the comments are the journal
-- replayed through reduce.lua, so no change can lose data. Events another
-- Neovim appends are picked up by reading the journal's tail.
-- Comments are the storage schema's records (see storage.lua).
--
-- This module is the store's public API; the work is done in store/:
-- record (a comment record), location (where the review is stored),
-- journal (the journal read into memory, and sealed),
-- segment (its files), lock, migrate (opening a review),
-- maintenance (sweeping crashed writers' temp files),
-- view (the comments as shown) and sync (the order
-- those run in for a sync or a change).
local M = {}

local journal = require('review.store.journal')
local location = require('review.store.location')
local log = require('review.log')
local maintenance = require('review.store.maintenance')
local record = require('review.store.record')
local reduce = require('review.reduce')
local roots = require('review.store.roots')
local snapshots = require('review.snapshots')
local storage = require('review.storage')
local state = require('review.store.state')
local sync = require('review.store.sync')
local track = require('review.track')
local utils = require('review.utils')
local view = require('review.store.view')

-- Where a comment is now, { sha, lnum, end_lnum, state } (see track.lua), or
-- nil for a record not read through the store (no id or anchor)
function M.pos(c)
  return record.pos(c)
end

-- Whether a comment's code changed since it was made (see track.lua)
function M.is_outdated(c)
  return record.is_outdated(c)
end

-- A comment's turns, oldest first (see record.turns)
function M.turns(c)
  return record.turns(c)
end

-- The text of a comment's newest agent turn, or nil (see record.last_agent_text)
function M.last_agent_text(c)
  return record.last_agent_text(c)
end

-- Whether a comment's last turn is a user's approve (see record.is_approved)
function M.is_approved(c)
  return record.is_approved(c)
end

-- A fingerprint of a comment's thread and code (see record.fingerprint)
function M.fingerprint(c)
  return record.fingerprint(c, track.code(c))
end

-- Whether a comment's last turn is an agent answer asking for a decision
-- (see record.awaits_approval)
function M.awaits_approval(c)
  return record.awaits_approval(c)
end

-- One turn as display text (see record.turn_line)
function M.turn_line(t)
  return record.turn_line(t)
end

-- The lines a comment is displayed at (see record.range)
-- Returns: lnum, end_lnum
function M.range(c)
  return record.range(c)
end

-- A comment as displayed: "[KIND] body", or "[KIND:L1-5] body" for a range
function M.headline(c)
  return record.headline(c)
end

-- Test hook: how long a fallback root is kept before git is asked again
-- (a fallback memoized now is kept no longer than that either)
function M._set_retry_ns(ns)
  location._set_retry_ns(ns)
end

-- Test hook: how close together debounced syncs (M.all with debounce) are
-- skipped
function M._set_sync_debounce_ns(ns)
  sync._set_debounce_ns(ns)
end

-- The review's journal: its directory of event segments, the source of truth
function M.events_dir()
  return state.review().events
end

-- The directory of the review's file snapshots (see snapshots.lua):
-- `snapshots/` in the storage dir, or `<storage_file>.snapshots`
function M.snapshots_dir()
  return state.review().snapshots
end

-- The project's storage directory (for an explicit storage_file, its directory)
function M.dir()
  return state.review().dir
end

-- The project root the storage dir belongs to, or nil for an explicit storage_file
function M.root()
  return state.review().root
end

-- Delete the temp files crashed writers left in the review's dirs (see
-- maintenance.sweep_tmp)
function M.sweep_tmp()
  maintenance.sweep_tmp(state.review())
end

-- Sweep the review's temp files once this session, 5s after startup (not in
-- the test suite, which sets vim.g._review_no_startup_sweep)
function M.schedule_startup_sweep()
  maintenance.schedule_startup_sweep()
end

-- Call fn(loc, ...) with the location resolved once and pinned, so
-- everything it does (snapshots.put, syncs, a change) uses that location
-- even if a fallback root's retry window expires meanwhile. Nests; the
-- previous pin is restored even if fn errors.
-- Returns: what fn returns
function M.with_location(fn, ...)
  return location.with_location(fn, ...)
end

-- The whole change (see sync.mutate_at), with the location resolved once
-- and pinned (see with_location). After a change that wrote events, an
-- in-repo review's root is recorded in the registry of roots (see
-- store/roots.lua), once per session: after the review's lock is released,
-- since the registry's lock is never taken inside it. A failure to record
-- it is warned of once and never undoes or refuses the change.
local function mutate(build)
  local wrote = false
  local function counting()
    local events, res = build()
    if #events > 0 then wrote = true end
    return events, res
  end
  local res = vim.F.pack_len(M.with_location(function(loc)
    return loc, sync.mutate_at(loc, counting)
  end))
  local loc = res[1]
  if wrote and res[2] ~= nil then
    local ok, err = roots.register(loc)
    if not ok then
      require('review.notify').once('roots-write:' .. roots.path(),
        string.format('could not record %s in %s: %s', tostring(loc.root), roots.path(), tostring(err)),
        vim.log.levels.WARN)
    end
  end
  return unpack(res, 2, res.n)
end

-- Called after any change to the comments, including ones read from disk
function M.set_on_change(fn)
  view.set_on_change(fn)
end

-- Also call fn after any change to the comments, alongside set_on_change's
-- callback: to the review whose events dir is `events`, or, without it, to
-- the cwd's. Returns a function that unsubscribes it.
function M.subscribe(fn, events)
  return view.subscribe(fn, events)
end

-- Call on_change after comments moved (a
-- relocation), without reading or writing the log: positions are never logged.
function M.refresh()
  view.render()
end

-- All comments, in creation order. Treat as read-only.
-- opts.debounce: for autocmds that fire in bursts (BufEnter, CursorHold):
-- skip the sync when the last such one ran under 200 ms ago with no other
-- sync since, in the same review (see sync.sync).
function M.all(opts)
  sync.sync(opts and { debounce = opts.debounce } or nil)
  return view.comments()
end

-- The live comments with no file or no valid line, which view.comments()
-- (so all()) never holds, in journal order, as record.normalize_unplaced
-- reads them: `lnum` and `end_lnum` nil, `filename` nil unless the record
-- has one. Synced as all() is. Treat as read-only.
function M.unplaced(opts)
  sync.sync(opts and { debounce = opts.debounce } or nil)
  local root, rebases = state.review().root, journal.rebases()
  local out = {}
  for _, r in ipairs(journal.comments()) do
    if not view.view_of(r, root, rebases) then
      table.insert(out, record.normalize_unplaced(r, root, rebases))
    end
  end
  return out
end

-- The comments as of the last sync, none run (see all). Treat as read-only.
function M.loaded()
  return view.comments()
end

-- The comments on the file whose utils.path_key is `key`, as of the last
-- sync (none is run: call all() first to sync), in creation order. Treat
-- as read-only.
function M.in_file(key)
  return view.in_file(key)
end

-- Whether `file` may be commented on: true, or false and the warning to show
-- (see location.committable)
---@return boolean ok
---@return string? refusal the warning to show, when not ok
function M.commentable(file)
  local ok, case, err = location.committable(file)
  if ok then return true end
  return false, location.refusal(file, case, err)
end

-- Add a comment
-- Returns: true if it was added, or false if it has no file or the change was
-- refused, and then the reason (a string, when one is known)
function M.add(item)
  if type(item.filename) == 'string' and item.filename ~= '' then
    -- Before the change: git must not run with the review's lock held
    local ok, why = M.commentable(item.filename)
    if not ok then return false, why end
  end
  local res, _, err = mutate(function()
    local c = record.normalize(item)
    if not c then return {}, false end
    -- Written root-relative in a per-project dir (see record.relativize);
    -- resolve() returns the location the change pinned
    local stored = record.relativize(storage.serialise(c), state.review())
    return { log.event('add', { comment = stored }) }, true
  end)
  if res == true then return true end
  return false, err
end

-- The comment with this id, or nil. Treat as read-only.
function M.get(id)
  sync.sync()
  return view.get(id)
end

-- The deleted comments, by id (kept in the log, so they can be restored).
-- Treat as read-only.
function M.trash()
  sync.sync()
  local root = state.review().root
  local out = {}
  for id, r in pairs(journal.trash()) do
    out[id] = view.view_of(r, root, journal.rebases()) or r
  end
  return out
end

-- The deleted comments, newest removal first: { id, op ('delete' or
-- 'clear'), ts (unix ms, or nil), comment (its view, or the raw record),
-- journal (the events dir it was read from, as events_dir()) }
function M.trash_list()
  sync.sync()
  return M.trash_entries()
end

-- As trash_list, from the review as loaded, without syncing
function M.trash_entries()
  local root = state.review().root
  local removed = journal.removed()
  local out = {}
  local key = journal.key()
  for i = #removed, 1, -1 do
    local e = removed[i]
    local r = journal.trashed(e.id)
    if r then
      table.insert(out, {
        id = e.id,
        op = e.op,
        ts = e.ts,
        journal = key,
        comment = view.view_of(r, root, journal.rebases()) or r
      })
    end
  end
  return out
end

-- The most recent removal: { op = 'delete', ids = { id } } for a delete, or
-- { op = 'clear', ids = {...} } holding every comment of the last clear still
-- in the trash; nil when the trash is empty
function M.last_removal()
  sync.sync()
  local removed = journal.removed()
  local last = removed[#removed]
  if not last then return nil end
  if last.op ~= 'clear' or last.eid == nil then return { op = last.op, ids = { last.id } } end
  local ids = {}
  for _, e in ipairs(removed) do
    if e.eid == last.eid and journal.trashed(e.id) then table.insert(ids, e.id) end
  end
  return { op = 'clear', ids = ids }
end

-- Make deleted comments live again: one restore event, holding the logged
-- record, per id in the trash, all in one append. An id that is live, or
-- in neither the review nor the trash, is skipped (nothing is logged for it).
-- Returns: { restored = n, live = { id... }, unknown = { id... } }, or nil
-- if the change was refused
function M.restore(ids)
  return mutate(function()
    local events, res, seen = {}, { restored = 0, live = {}, unknown = {} }, {}
    for _, id in ipairs(ids) do
      local r = journal.trashed(id)
      if seen[id] then
        -- listed twice: restored (or reported) once
      elseif journal.get(id) then
        table.insert(res.live, id)
      elseif not r then
        table.insert(res.unknown, id)
      else
        table.insert(events, log.event('restore', { id = id, comment = r }))
      end
      seen[id] = true
    end
    res.restored = #events
    return events, res
  end)
end

-- Whether two anchors name different lines of different content
local function anchor_changed(old, new)
  old = old or {}
  return old.sha ~= new.sha or old.lnum ~= new.lnum or old.end_lnum ~= new.end_lnum
end

-- Re-anchor comments: `changes` is a list of { id = ..., anchor = { sha,
-- lnum, end_lnum, lines, before, after } }. One update event per comment
-- whose anchor actually changes, setting the anchor and the record's
-- top-level lnum/end_lnum to match (never pos, which is derived and kept in
-- memory only), with the previous values in `prev`. A comment that is gone,
-- or an anchor with no snapshot sha, is skipped.
-- Returns: number of comments updated, or nil if the change was refused
function M.update(changes)
  return mutate(function()
    local events = {}
    for _, ch in ipairs(changes) do
      local a = record.parse_anchor(ch.anchor)
      local r = journal.get(ch.id)
      if r and a and a.sha and anchor_changed(r.anchor, a) then
        table.insert(events, log.event('update', {
          id = ch.id,
          set = { anchor = a, lnum = a.lnum, end_lnum = a.end_lnum },
          prev = { anchor = r.anchor, lnum = r.lnum, end_lnum = r.end_lnum },
        }))
      end
    end
    return events, #events
  end)
end

-- Change a comment's text and/or type: one update event setting whichever
-- of `body` and `kind` (a type key, any case; optional) differ from the
-- comment, with their previous values (as shown, so a legacy record's
-- `text`) in `prev`. Nothing is logged when the comment is gone or neither
-- changes. A kind that is not a configured type is refused, unless it is the
-- comment's own (so the text of a comment whose type was dropped from the
-- config can still be edited).
-- Returns: 'edited', 'unchanged', 'missing' (no live comment with this id),
-- or nil if the body isn't a non-empty string, the kind isn't a string or is
-- a new unconfigured type (then saying so), or the change was refused, and
-- then the reason (a string, when one is known)
function M.edit(id, body, kind)
  if type(body) ~= 'string' or body == '' then return nil end
  if kind ~= nil and type(kind) ~= 'string' then return nil end
  kind = kind and kind:lower()
  local unknown_kind = false
  local res, _, err = mutate(function()
    local r = journal.get(id)
    local c = r and view.view_of(r, state.review().root, journal.rebases())
    if not c then return {}, 'missing' end
    local set, prev = {}, {}
    if c.body ~= body then set.body, prev.body = body, c.body end
    if kind and kind ~= c.kind then
      if not utils.get_comment_type_config(kind) then
        unknown_kind = true
        return {}, nil
      end
      set.kind, prev.kind = kind, c.kind
    end
    if next(set) == nil then return {}, 'unchanged' end
    return { log.event('update', { id = id, set = set, prev = prev }) }, 'edited'
  end)
  if unknown_kind then return nil, 'unknown comment type: ' .. kind end
  if res == nil then return nil, err end
  return res
end

-- Append one turn to comment `id` (one reply event), after `guard`, when
-- given, allows it: guard(c) is called under the lock with the comment as
-- shown and returns nil to go on, or the result to return without writing.
-- A user approve is written only when `seen` is the fingerprint of the
-- comment as it is then (see M.fingerprint); otherwise nothing is written.
-- Returns: 'replied' (then, when `seen` matched, the fingerprint of the
-- comment after the write), 'missing' (no live comment with this id),
-- 'changed' (an approve whose `seen` is missing or not the comment's
-- fingerprint), the guard's result, or nil if the turn is malformed or the
-- change was refused, and then the reason (a string, when one is known)
local function append_turn(id, author, kind, text, guard, seen)
  -- The event's own eid and ts are added by log.event: stand-ins here
  if not reduce.valid_turn({ eid = '', ts = 0, author = author, kind = kind, text = text }) then return nil end
  local after
  local res, _, err = mutate(function()
    local r = journal.get(id)
    local c = r and view.view_of(r, state.review().root, journal.rebases())
    if not c then return {}, 'missing' end
    -- Property: an approve is written only for a thread and code you had on
    -- screen. Three rules keep it:
    -- 1. `seen` (the fingerprint of what was drawn, see edit.mark_seen) is
    --    computed where a thread is drawn, never from a read after a write.
    -- 2. The check runs here, after the sync and under the same lock as the
    --    append, and in append_turn, so no caller (store.reply included) can
    --    skip it.
    -- 3. The fingerprint after the write is built from the inputs the check
    --    used (the live thread, which matched `seen`, plus this turn, and the
    --    same code), not from a fresh read that could include later changes.
    local code, live
    if kind == 'approve' or seen ~= nil then
      code = track.code(c)
      live = record.fingerprint(c, code)
    end
    if kind == 'approve' and seen ~= live then return {}, 'changed' end
    local stop = guard and guard(c)
    if stop then return {}, stop end
    if seen ~= nil and seen == live then
      local turn = { author = author, kind = kind, text = text }
      local replies = vim.list_extend(vim.list_slice(c.replies or {}), { turn })
      after = record.fingerprint(vim.tbl_extend('force', c, { replies = replies }), code)
    end
    return { log.event('reply', { id = id, author = author, kind = kind, text = text }) }, 'replied'
  end)
  if res == nil then return nil, err end
  return res, after
end

-- Append one turn to a comment's conversation: one reply event, so the
-- turns before it stay as they are. `author` is 'user' or 'agent'; `kind`
-- 'reply' (text a non-empty string), or, for a user only, 'approve' or
-- 'unapprove' (text optional). Every call writes, even one repeating the
-- last turn.
-- An approve needs `seen`, the fingerprint of the comment as the user read
-- it (see M.fingerprint); for any turn, a `seen` that still matches gives
-- the comment's fingerprint after the write.
-- Returns: 'replied' (then that fingerprint, or nil), 'missing' (no live
-- comment with this id), 'changed' (an approve whose `seen` is missing or no
-- longer the comment's fingerprint: nothing is written), or nil if the turn
-- is malformed or the change was refused, and then the reason (a string,
-- when one is known)
function M.reply(id, author, kind, text, seen)
  return append_turn(id, author, kind, text, nil, seen)
end

-- Answer a comment (whoever reviewed it, e.g. an agent answering the
-- review): an agent reply turn added to its conversation (see M.reply), so
-- every earlier answer is kept. Every call writes, even one repeating the
-- last answer. The `response` field of an old record is only read (see
-- record.turns), never written.
-- Returns: 'responded', 'missing' (no live comment with this id), or nil if
-- the text isn't a non-empty string or the change was refused, and then the
-- reason (a string, when one is known)
function M.respond(id, text)
  local res, err = M.reply(id, 'agent', 'reply', text)
  if res == 'replied' then return 'responded' end
  return res, err
end

-- Approve (`on`) the agent's last answer to a comment, or take the approval
-- back: a user approve or unapprove turn (see M.reply). Approval is never
-- stored: it is read from the turns (see is_approved), and the check here
-- runs under the lock, on the turns as they are then. Nothing is logged
-- when there is nothing to approve (the agent has not answered yet), when
-- the comment is already approved, or when there is nothing to take back
-- (the comment is not approved). Approving again after taking the approval
-- back needs no new answer: it approves the same last answer.
-- Approving writes only when `seen` is the comment's fingerprint as it is
-- then (see M.fingerprint); a withdraw takes `seen` only to return the
-- fingerprint after it, and never checks it.
-- Returns: 'replied' (then the fingerprint after the write, when `seen`
-- matched), 'no_reply' (on: the agent has not answered), 'unchanged' (on:
-- already approved; off: not approved), 'changed' (on: `seen` is missing or
-- no longer the comment's fingerprint), 'missing' (no live comment with
-- this id), or nil if the change was refused, and then the reason (a string,
-- when one is known)
function M.set_approve(id, on, seen)
  if on then
    return append_turn(id, 'user', 'approve', nil, function(c)
      if record.is_approved(c) then return 'unchanged' end
      if not record.last_agent_text(c) then return 'no_reply' end
      return nil
    end, seen)
  end
  return append_turn(id, 'user', 'unapprove', nil, function(c)
    if not record.is_approved(c) then return 'unchanged' end
    return nil
  end, seen)
end

-- Remove every comment for which pred(comment) is true: one delete event,
-- holding the comment, per match
-- Returns: number removed, or nil if the change was refused (unreadable file)
-- or failed, and then 'partial' when some of the deletes may have landed
function M.remove_if(pred)
  return mutate(function()
    local root = state.review().root
    local events = {}
    for _, r in ipairs(journal.comments()) do
      local c = view.view_of(r, root, journal.rebases())
      if c and pred(c) then
        table.insert(events, log.event('delete', { id = r.id, comment = r }))
      end
    end
    return events, #events
  end)
end

-- Remove the comment with this id
-- Returns: number removed (0 if there is none), or nil if the change was
-- refused or failed (and 'partial', as for remove_if)
function M.remove(id)
  return M.remove_if(function(c) return c.id == id end)
end

-- Remove every comment, or with `ids` only the comments listed (one clear
-- event holding them all). With `ids`, nothing is removed unless every id
-- names a live comment.
-- Returns: true; with `ids`, the list of ids that name no live comment when
-- some do (nothing logged); or nil if the change was refused
function M.clear(ids)
  return mutate(function()
    if not ids then
      local comments = journal.comments()
      if #comments == 0 then return {}, true end
      return { log.event('clear', { comments = comments }) }, true
    end
    local comments, missing, seen = {}, {}, {}
    for _, id in ipairs(ids) do
      if not seen[id] then
        seen[id] = true
        local record = journal.get(id)
        if record then table.insert(comments, record) else table.insert(missing, id) end
      end
    end
    if #missing > 0 then return {}, missing end
    if #comments == 0 then return {}, true end
    return { log.event('clear', { comments = comments }) }, true
  end)
end

-- Replay the whole journal again
-- Returns: ok (boolean), message (string)
function M.reload()
  local ok, err = sync.sync({ full = true })
  if not ok then return false, err end
  return true, string.format('Review loaded: %d comments', #view.comments())
end

-- utils (a leaf) reaches the store and snapshots through these
utils.bind_store({
  range = function(c) return M.range(c) end,
  is_outdated = function(c) return M.is_outdated(c) end,
  is_approved = function(c) return M.is_approved(c) end,
  hash = function(lines) return snapshots.hash(lines) end,
})

return M
