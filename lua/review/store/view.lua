-- The comments as shown: the normalized view of the replayed log's records
-- (view_of), and the list of them (set by sync, read by everything else).
local M = {}

local record = require('review.store.record')
local track = require('review.track')
local state = require('review.store.state')
local utils = require('review.utils')

-- This module's state, per store (store/state.lua):
-- comments: the live comments, normalized: the view of the replayed log's
--   comments
-- by_path: the live comments by the utils.path_key of their file (see
--   in_file); nil until first used after set_comments
-- by_id: the live comments by id (see get); nil until first used after
--   set_comments
-- unresolved: the key in by_path of each filename whose path did not
--   resolve when the index was built (its file or a directory on its path
--   was missing), so in_file can notice when one now resolves to another key
local st = state.slot('view', function()
  return { comments = {}, by_path = nil, by_id = nil, unresolved = {} }
end)
local EMPTY = setmetatable({}, { __newindex = function() error('read-only', 2) end })
local on_change = function(_) end
-- Further change callbacks (store.subscribe), keyed by their unsubscribe
-- token: { fn, events }, events the events dir of the review they follow, or
-- nil for the cwd's review
local subscribers = {}

-- A review-list row's text for comment `c`, whose pos is `p` (from
-- track.positions; nil when it has none): its headline, with
-- " | Response: reply" when it has one, after "[approved] " when it is
-- approved and, before that, "[outdated] " when it is outdated. First lines
-- only: a newline would break the picker row.
-- Returns: text, lnum, end_lnum
function M.row_text(c, p)
  -- As record.range and record.is_outdated read a pos
  local r = p or c.anchor or c
  local lnum = r.lnum or c.lnum
  local end_lnum = r.end_lnum or lnum
  local text = record.headline(c, lnum, end_lnum):match('^[^\n]*')
  local reply = record.last_agent_text(c)
  if reply then
    text = text .. ' | Response: ' .. reply:match('^[^\n]*')
  end
  -- record, not the store: the store requires this module
  if record.is_approved(c) then text = '[approved] ' .. text end
  if p ~= nil and p.state == 'outdated' then text = '[outdated] ' .. text end
  return text, lnum, end_lnum
end

-- The normalized comment for each logged record, so a record is normalized
-- once and an unchanged comment keeps its identity across changes: { root,
-- rebases, nreb, c }, c false for a record that can't be shown (no file or
-- no valid line number). Keyed on the record, and recomputed when asked for
-- with another root (a relative filename resolves against it) or other
-- rebases. Rebases only grow (in place, or in a new state table), so their
-- identity and length are key enough.
local views = setmetatable({}, { __mode = 'k' })

-- The comment shown for logged record `r` of the review whose project root
-- is `root` (nil for an explicit storage_file): relative filenames resolve
-- against it, and absolute ones under one of `rebases` (the review's old
-- roots, journal.rebases()) are moved under it (see record.normalize)
function M.view_of(r, root, rebases)
  local v = views[r]
  local nreb = rebases and #rebases or 0
  if v == nil or v.root ~= root or v.rebases ~= rebases or v.nreb ~= nreb then
    local c = record.normalize(r, root, rebases) or false
    if c then
      -- Derived, never logged: a comment from before anchors is anchored at
      -- its line with no snapshot (the fallback search handles it). Its
      -- position is never stored here: track.pos computes it.
      c.anchor = c.anchor or { lnum = c.lnum, end_lnum = c.end_lnum }
    end
    v = { root = root, rebases = rebases, nreb = nreb, c = c }
    views[r] = v
  end
  return v.c or nil
end

-- Render the comments: run on_change, and the subscribers of the review
-- rendered. Never called with the lock held. Only a store made `shown`
-- (store/state.lua) is rendered: any other does nothing. on_change is told
-- the changed store's comments, but redraws every shown review's signs. A
-- subscriber of a given review (its events dir) is told of that review's
-- changes in whichever store renders it; one of no review, of those of the
-- default store, which follows the cwd.
function M.render()
  local current = state.current()
  if not current.shown then return end
  on_change(st().comments)
  local events
  for _, s in pairs(subscribers) do
    if s.events == nil then
      if current == state.default() then s.fn(st().comments) end
    else
      events = events or state.review().events
      if s.events == events then s.fn(st().comments) end
    end
  end
end

-- The comments, in creation order. Treat as read-only.
function M.comments() return st().comments end

-- Replace the comments (a sync read the log)
function M.set_comments(list)
  local s = st()
  s.comments = list
  s.by_path = nil
  s.by_id = nil
  s.unresolved = {}
end

-- The live comments on the file whose utils.path_key is `key`, in creation
-- order (an empty list when none). Treat as read-only. The index is built
-- on first use after the comments change. A path that did not resolve when
-- it was built (a file not yet created) is checked again on each use, and
-- the index is rebuilt once it resolves to another key, so it is never
-- stale; when every path resolved, that check costs nothing.
function M.in_file(key)
  local s = st()
  if s.by_path and next(s.unresolved) then
    for filename, k in pairs(s.unresolved) do
      if utils.path_key(filename) ~= k then
        s.by_path = nil
        break
      end
    end
  end
  if not s.by_path then
    local by_path, unresolved = {}, {}
    s.by_path, s.unresolved = by_path, unresolved
    local keys = {}
    for _, c in ipairs(s.comments) do
      local k = keys[c.filename]
      if not k then
        k = utils.path_key(c.filename)
        keys[c.filename] = k
        if not vim.uv.fs_realpath(vim.fn.fnamemodify(c.filename, ':p')) then
          unresolved[c.filename] = k
        end
      end
      local list = by_path[k]
      if not list then
        list = {}
        by_path[k] = list
      end
      table.insert(list, c)
    end
  end
  return s.by_path[key] or EMPTY
end

-- The live comment with this id, or nil (the same table comments() lists).
-- Treat as read-only. The index is built on first use after the comments
-- change.
function M.get(id)
  local s = st()
  if not s.by_id then
    local by_id = {}
    s.by_id = by_id
    for _, c in ipairs(s.comments) do
      if by_id[c.id] == nil then by_id[c.id] = c end
    end
  end
  return s.by_id[id]
end

-- Called after any change to the comments, including ones read from disk
function M.set_on_change(fn)
  on_change = fn
end

-- Also call fn after any change to the comments, alongside set_on_change's
-- callback: to the comments of the review whose events dir is `events`, or,
-- without it, of the cwd's review. Returns a function that unsubscribes it.
function M.subscribe(fn, events)
  local token = {}
  subscribers[token] = { fn = fn, events = events }
  return function() subscribers[token] = nil end
end

-- track.positions reads a file's comments through this (track sits below
-- the store, so it cannot require it)
track.set_in_file(function(key) return M.in_file(key) end)

return M
