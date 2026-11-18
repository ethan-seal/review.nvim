-- The review's journal (docs/journal.md), read into memory: the events
-- replayed through reduce.lua, and where reading got to. It reads, appends
-- to, seals and checkpoints the journal (numbered segments in `events/`,
-- checkpoints in `checkpoints/`); it also runs a review shown read-only
-- from a comments.json (mode 'readonly'). Deciding which (and migrating
-- comments.json) is store/migrate.lua's job.
--
-- The state is private: callers get views of it (comments, get, trash,
-- removed, has_import) at each use, and never a table to keep or change.
local M = {}

local checkpoint = require('quickfix-review.store.checkpoint')
local config = require('quickfix-review.config')
local location = require('quickfix-review.store.location')
local lock = require('quickfix-review.store.lock')
local log = require('quickfix-review.log')
local notify = require('quickfix-review.notify')
local reader = require('quickfix-review.store.reader')
local reduce = require('quickfix-review.reduce')
local segment = require('quickfix-review.store.segment')

local uv = vim.uv or vim.loop

-- A checkpoint is written once the tail past the newest one is this large
-- (or checkpoint_every events long)
M.CHECKPOINT_BYTES = 256 * 1024

-- The journal replayed: records as logged, and the trash
local reduced = reduce.new()
-- What `reduced` reflects:
-- { key = the review (loc.events), loc, mode = nil (no journal yet), 'v3'
--   or 'readonly', reader (where the journal was read to: a cursor over its
--   segments, store/reader.lua; non-nil exactly when mode is 'v3'), imports
--   (the source_sha256 of every import), since = { events, bytes } (the tail
--   read past the newest checkpoint this instance knows), readonly_key (the
--   comments.json version loaded, for 'readonly') }
local synced

-- Unreadable lines already warned about, by file path and header id, so
-- each is warned about once
local seen = {}

local function seen_lines(path, id)
  local key = path .. '\0' .. tostring(id)
  seen[key] = seen[key] or {}
  return seen[key]
end

local function fresh(loc, mode)
  return { key = loc and loc.events, loc = loc, mode = mode, imports = {}, since = { events = 0, bytes = 0 } }
end
synced = fresh(nil, nil)

-- Forget the review in memory and start on the one at `loc`, with no
-- journal loaded yet (the next sync loads it)
function M.switch(loc)
  synced = fresh(loc, nil)
  reduced = reduce.new()
end

-- The review in memory (loc.events of its location), or nil
function M.key() return synced.key end

-- nil (no journal yet), 'v3' or 'readonly'
function M.mode() return synced.mode end

-- The error the review is currently refused for, so it is reported once
-- rather than on every read and change
local bad_notified = nil

function M.refuse(e)
  if e ~= bad_notified then
    bad_notified = e
    vim.notify('quickfix-review: ' .. e .. '; the review will not be modified until the file is fixed',
      vim.log.levels.ERROR)
  end
  return false, e
end

-- The review read fine: a later refusal is reported again
function M.clear_refusal() bad_notified = nil end

-- Run fn with the review's lock held (store/lock.lua), creating the storage
-- dir first (and, in the repo, seeding local/.gitignore and
-- events/.gitattributes: every writer comes through here). Nested calls on
-- the same review (a sync inside a change) run under the outer lock;
-- another review's lock is taken as usual.
-- Returns: true and fn's two results, or false and the lock error
function M.locked(loc, fn)
  local mk_ok, mk_err = location.mkdir_for(loc.flock)
  if not mk_ok then return false, 'Could not create ' .. vim.fn.fnamemodify(loc.flock, ':h') .. ': ' .. mk_err end
  local seeded, serr = location.seed_markers(loc)
  if not seeded then return false, tostring(serr) end
  -- Through the module table, so tests can wrap lock.with_lock
  local ok, got, a, b = pcall(lock.with_lock, loc, fn)
  if not ok then error(got, 0) end
  return got, a, b
end

-- Apply events read from a segment to `state`, noting imports in
-- `imports`; `where` names the file, for the duplicate warning. When
-- `ids` is a table, every comment id the events mention is set in it, and
-- when `records` is a list too, every comment record they carry is appended
-- to it (reduce.event_ids, read before the event is applied and pruned)
local function apply(state, imports, events, where, ids, records)
  for _, ev in ipairs(events) do
    if ids then reduce.event_ids(ev, ids, records) end
    if ev.op == 'import' and type(ev.source_sha256) == 'string' then
      imports[ev.source_sha256] = true
    end
    local _, ignored = reduce.apply(state, ev)
    -- A reply event read twice is not a comment: nothing to warn about
    if ignored == 'duplicate' and ev.op ~= 'reply' then
      notify.once('duplicate', string.format('ignoring logged comments whose id is already in the review'
        .. ' (first: event %s in %s)', tostring(ev.eid), where), vim.log.levels.WARN)
    end
  end
end

-- Where events read from the journal go: sink(events, path, from, to), the
-- events of bytes [from, to) of the segment at `path`, applies them to
-- `state` (apply, with `ids` and `records`) and counts them, and the bytes
-- read, into `since`. Returns sink, and a function giving how many events
-- it was handed
local function sink_into(state, imports, since, ids, records)
  local count = 0
  local function sink(events, path, from, to)
    apply(state, imports, events, path, ids, records)
    since.events = since.events + #events
    since.bytes = since.bytes + to - from
    count = count + #events
  end
  return sink, function() return count end
end

-- The headers of the segments of the journal in `events` (a dir), checked:
-- numbered 1..N with no gap, all of one journal_id.
-- Returns: { segs = { n... }, journal_id }, or nil and an error
function M.inspect(events)
  local segs = segment.list(events)
  if #segs == 0 then return nil, 'no segments in ' .. events end
  local journal_id
  for i, n in ipairs(segs) do
    local path = segment.path(events, n)
    if n ~= i then return nil, string.format('%s is missing (the journal has a gap)', segment.path(events, i)) end
    local h, rerr = log.read_header(path)
    if rerr then return nil, rerr end
    if h and log.too_new(h) then
      return nil, string.format('%s was written by a newer version of quickfix-review (format v%s, this'
        .. ' version reads up to v%d); upgrade the plugin to read or change it', path, tostring(h.v), log.VERSION)
    end
    if not h then return nil, path .. ' has no header line' end
    if h.v ~= log.VERSION then return nil, string.format('%s is not a v%d segment', path, log.VERSION) end
    if not journal_id then
      journal_id = h.journal_id
    elseif h.journal_id ~= journal_id then
      return nil, string.format('%s belongs to another journal (journal_id %s, not %s)', path,
        tostring(h.journal_id), journal_id)
    end
  end
  return { segs = segs, journal_id = journal_id }
end

-- How many times a load reads the journal before giving up on one that
-- keeps changing under it
local TRIES = 3

-- Replay the journal in `events` into a new state, from its newest valid
-- checkpoint in `checkpoints` (unless that is nil), through a reader
-- (store/reader.lua) that is then where the journal was read to. Only
-- reads. When `ids` is a table, the ids the replayed events mention are
-- collected in it (see apply) and returned as .ids, and with `records` a
-- list the comment records they carry, returned as .records; pass
-- checkpoints = nil for every event.
--
-- Property: what is returned (the state, imports, ids and records) is of
-- the complete lines of exactly the bytes the reader says it has read, so
-- no checkpoint written from it pairs old comments with new bytes.
--
-- A replay is up to TRIES tries, each one: inspect (its checks only), the
-- newest checkpoint checkpoint.load accepts, reader.new at it, reader.read
-- to the end. A try the journal changed under ('stale') is dropped, and
-- another made.
-- - Rule A, a checkpoint and the lines after it are one read.
--   checkpoint.verify checks the prefix of its read of the segment, whole,
--   and reader.new parses the rest of that same read: a segment replaced
--   between the check and the read can't pair the one's prefix with the
--   other's lines.
-- - Rule B, segments are found by reading them. The reader starts in the
--   checkpoint's segment (or segment 1) and moves on while a next one can
--   be read, never walking inspect's list: a segment created after inspect
--   is read like any other.
-- - Rule C, a try is kept whole or not at all. Each try builds its own
--   state, reader, ids and records, and only a try whose reader.read
--   returned true is returned, its ids and records copied into the
--   caller's: a stale try's lines are of bytes that no longer exist.
-- Returns: { state, imports, since = { events, bytes } (what was read past
-- the checkpoint), reader, journal_id, ids, records }, or nil and an error
function M.replay(events, checkpoints, ids, records)
  for _ = 1, TRIES do
    local j, err = M.inspect(events)
    if not j then return nil, err end
    local state, imports = reduce.new(), {}
    local since = { events = 0, bytes = 0 }
    local try_ids, try_records = ids and {} or nil, records and {} or nil
    local at
    if checkpoints then
      -- Each unchanged sealed segment hashed at most once in this try
      local observe = segment.observer(events)
      for _, cp in ipairs((checkpoint.list(checkpoints))) do
        at = checkpoint.load(cp.path, { events = events, journal_id = j.journal_id }, observe)
        if at then
          state, imports = at.state, at.imports
          break
        end
      end
    end
    -- After the checkpoint: the state and imports are the ones it gave
    local sink = sink_into(state, imports, since, try_ids, try_records)
    local function seen(path) return seen_lines(path, j.journal_id) end
    -- Through the module table, so tests can wrap reader.new and reader.read
    local R, rerr = reader.new(events, j.journal_id, at, sink, seen)
    if R == nil then return nil, rerr end
    if R ~= 'stale' then
      local res, perr = reader.read(R, sink)
      if res == nil then return nil, perr end
      if res == true then
        if ids then
          for id in pairs(try_ids) do ids[id] = true end
        end
        if records then vim.list_extend(records, try_records) end
        return {
          state = state, imports = imports, since = since, reader = R, journal_id = j.journal_id,
          ids = ids, records = records,
        }
      end
    end
  end
  return nil, events .. ' kept changing while it was read'
end

-- Load the journal at `loc` (from its newest valid checkpoint, unless
-- opts.full): the review in memory is taken from a replay that succeeded,
-- and from nothing else. On failure nothing changes.
-- Returns: ok, err
function M.load(loc, opts)
  local r, err = M.replay(loc.events, not (opts and opts.full) and loc.checkpoints or nil)
  if not r then return false, err end
  synced = fresh(loc, 'v3')
  synced.reader, synced.imports, synced.since = r.reader, r.imports, r.since
  reduced = r.state
  return true, nil
end

-- Show `records` (serialised comments) read-only for the review at `loc`,
-- loaded from the comments.json version `key`
function M.load_readonly(loc, records, key)
  synced = fresh(loc, 'readonly')
  synced.readonly_key = key
  reduced = reduce.new()
  reduce.apply(reduced, { op = 'import', comments = records })
end

-- The comments.json version shown read-only, or nil
function M.readonly_key() return synced.mode == 'readonly' and synced.readonly_key or nil end

-- The error for a change to a review loaded read-only, or nil
function M.readonly_error(loc)
  if not (synced.mode == 'readonly' and synced.key == loc.events) then return nil end
  return string.format('%s is not writable: %s is shown read-only; the change was not saved', loc.dir, loc.path)
end

-- Read what was appended since the last read, through the reader
-- (store/reader.lua: reader.read). A file that was replaced, shrank,
-- vanished or was rewritten, or a segment of another journal, means the
-- review must be loaded again (`stale`). On failure nothing changes.
-- Returns: ok, err, changed, stale
function M.read_tail(loc)
  if synced.key ~= loc.events or synced.mode ~= 'v3' then return true, nil, false, true end
  local sink, count = sink_into(reduced, synced.imports, synced.since)
  local res, err = reader.read(synced.reader, sink)
  if res == 'stale' then return true, nil, count() > 0, true end
  if not res then return false, err, count() > 0, false end
  return true, nil, count() > 0, false
end

-- The file mode of the review's files: the active file's, so a private
-- review stays private
local function file_mode()
  local R = synced.reader
  local st = R and uv.fs_stat(R.path)
  return st and bit.band(st.mode, 511) or 420
end

-- Start the journal at `loc`: segment 1, holding a new header and
-- `events` (an import, when migrating comments.json), created complete.
-- Call with the lock held; the next sync loads it.
-- Returns: 'created', 'exists', or nil and an error
function M.create(loc, events, mode)
  local all = { log.segment_header(log.new_journal_id(), 1) }
  vim.list_extend(all, events or {})
  local tmp_dir, terr = location.ensure_tmp(loc)
  if terr then return nil, terr end
  return segment.create(loc.events, 1, all, mode, tmp_dir)
end

-- Append `events` to the active segment. Call with
-- the lock held, right after a sync: the active segment is then the
-- highest-numbered one. Memory changes only by reading it back (a sync).
-- Returns: as log.append
function M.append(loc, events)
  if synced.key ~= loc.events or synced.mode ~= 'v3' then
    return false, 'the review is not loaded'
  end
  local path = synced.reader.path
  -- log.append creates a missing file: never a segment without its header
  if not uv.fs_stat(path) then return false, path .. ' is missing' end
  return log.append(path, events)
end

-- A positive number option, or its default
local function option(name)
  local v = config.options[name]
  if type(v) == 'number' and v > 0 then return v end
  return config.defaults[name]
end

-- Write a checkpoint at the current position, the state encoded before the
-- lock is taken (unless the caller holds it). The tail counts restart. Not
-- written (an error) when the hashes of the bytes the state came from are
-- not all known: load would reject it.
-- Returns: ok, err
function M.write_checkpoint(loc)
  if synced.mode ~= 'v3' or synced.key ~= loc.events then return true, nil end
  local R = synced.reader
  local seg, offset = R.seg, R.offset
  -- The active segment as read into the state, up to the position
  local prefix_sha, refs = reader.prefix(R)
  if not prefix_sha then return false, 'no checkpoint written: ' .. tostring(refs) end
  local sealed = {}
  for i = 1, seg - 1 do
    sealed[i] = R.sealed[i]
    if not sealed[i] then return false, 'no checkpoint written: segment ' .. i .. ' was not hashed' end
  end
  local encoded, err = checkpoint.encode(R.journal_id, seg, offset, R.lines, reduced, synced.imports,
    refs, prefix_sha, sealed)
  if not encoded then return false, err end
  local j = { events = loc.events, journal_id = R.journal_id }
  local mode = file_mode()
  local got, ok, werr = M.locked(loc, function()
    return checkpoint.write(loc.checkpoints, j, seg, offset, encoded, mode, option('checkpoint_keep'))
  end)
  if not got then return false, ok end
  local now = synced.reader
  if ok and now and now.seg == seg and now.offset == offset then synced.since = { events = 0, bytes = 0 } end
  return ok, werr
end

-- Whether the tail past the newest checkpoint is long enough for another
function M.checkpoint_due()
  return synced.mode == 'v3'
    and (synced.since.events >= option('checkpoint_every') or synced.since.bytes >= M.CHECKPOINT_BYTES)
end

-- Seal the active segment if it has grown past segment_max_bytes: write
-- its .refs, create the next segment (its header only), move to it and
-- write a checkpoint there. Call with the lock held, right after a sync.
-- A failure is only warned about: every event is already in the journal.
-- Returns: true if a new segment was started
function M.seal_if_due(loc)
  if synced.mode ~= 'v3' or synced.key ~= loc.events then return false end
  local R = synced.reader
  local path = R.path
  local st = uv.fs_stat(path)
  if not st or st.size < option('segment_max_bytes') then return false end
  local mode = file_mode()
  local n = R.seg
  local function warn(e)
    vim.notify('quickfix-review: could not seal ' .. path .. ': ' .. tostring(e), vim.log.levels.WARN)
    return false
  end
  local ok, err = segment.write_refs(loc.events, loc.refs, n, mode)
  if not ok then return warn(err) end
  -- The sync below hashes segment n as it moves on (store/reader.lua)
  local tmp_dir, terr = location.ensure_tmp(loc)
  if terr then return warn(terr) end
  local created, cerr = segment.create(loc.events, n + 1, { log.segment_header(R.journal_id, n + 1) }, mode,
    tmp_dir)
  if not created then return warn(cerr) end
  local rok, rerr, _, stale = M.read_tail(loc)
  -- The journal changed since the sync (a sealed segment rewritten, see
  -- store/reader.lua): the segment is sealed, and the next sync loads the
  -- review again, so there is nothing to warn about. The stale read changed
  -- nothing, so that sync sees the change again.
  if rok and stale then return false end
  local now = synced.reader
  if not rok or not now or now.seg ~= n + 1 then
    return warn(rerr or 'the new segment could not be read')
  end
  M.write_checkpoint(loc)
  return true
end

-- Write a checkpoint if events were read past the newest one (on exit), or
-- always with `force` (:ReviewSave). Only a cache: a failure is returned,
-- never fatal.
-- Returns: ok, err
function M.flush(force)
  if synced.mode ~= 'v3' or not synced.loc then return true, nil end
  if synced.since.events == 0 and not force then return true, nil end
  return M.write_checkpoint(synced.loc)
end

-- Where the review is read to: { mode, path, seg, offset, journal_id }
function M.position()
  local R = synced.reader or {}
  return { mode = synced.mode, path = R.path, seg = R.seg, offset = R.offset, journal_id = R.journal_id }
end

-- Test hook: a copy of the reader (store/reader.lua), or nil
function M._reader() return vim.deepcopy(synced.reader) end

-- Views of the state. Treat every table returned as read-only.

-- The live comment records, in the order they were added
function M.comments() return reduced.comments end

-- The live record with this id, or nil
function M.get(id) return reduce.get(reduced, id) end

-- The trashed record with this id, or nil
function M.trashed(id) return reduced.trash[id] end

-- The trashed records, by id
function M.trash() return reduced.trash end

-- The removals, in the order they were made: { id, op, eid, ts }...
function M.removed() return reduced.removed end

-- The old project roots of the review (rebase events, see reduce.lua), or
-- nil for a state from before them
function M.rebases() return reduced.rebases end

-- Whether an import with this source_sha256 is in the journal
function M.has_import(sha) return synced.imports[sha] == true end

return M
