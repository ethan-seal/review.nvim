-- The :ReviewHistory view: the event history rows of a comment or of the
-- last events, read from the review's journal segments.
local M = {}

local history = require('review.history')
local journal = require('review.store.journal')
local log = require('review.log')
local record = require('review.store.record')
local segment = require('review.store.segment')
local state = require('review.store.state')
local store = require('review.store')
local sync = require('review.store.sync')
local scope = require('review.scope')
local utils = require('review.utils')

-- The unreadable lines of each file (by path) already warned about, so
-- :ReviewHistory warns about each once rather than on every call
local history_seen = {}

-- The event history rows of comment `id`, or of the last 50 events, of the
-- review current in the store (scope.run chooses it). The journal's segments
-- are read newest first: for the last 50, only back until there are 50
-- events; for a comment, all of them.
local function rows_here(id)
  id = id ~= '' and id or nil
  local fs = state.fs()
  local function read(path)
    history_seen[path] = history_seen[path] or {}
    return log.read(path, 0, 0, history_seen[path], fs)
  end
  local loc = state.review()
  -- This project's journal, for its rebases (see below): loaded if another
  -- project's is (e.g. after a :cd with no sync since); a sync otherwise
  -- would read (and warn about) what is read below
  if journal.key() ~= loc.events then
    sync.sync()
    loc = state.review()
  end
  local segs = segment.list(loc.events, fs)
  if #segs == 0 then return nil, 'no segments in ' .. loc.events end
  local events = {}
  for i = #segs, 1, -1 do
    local r, err = read(segment.path(loc.events, segs[i]))
    if not r then
      if i == #segs then return nil, err end
      break
    end
    events = vim.list_extend(vim.list_extend({}, r.events), events)
    if id == nil and #events >= history.LIMIT then break end
  end
  -- Logged filenames resolved as the store does: a relative one against the
  -- project root (not the cwd), an absolute one under an old root (from
  -- before an adopt) under the current root
  local root, rebases = loc.root, journal.rebases()
  return history.rows(events, id, nil, function(f) return record.resolve_filename(f, root, rebases) end)
end

-- The history rows of the review of the current file (see scope.lua), or of
-- the cwd's for a buffer with no file: comment `id`'s, or the last 50 events
-- Returns: the rows; or nil and why
function M.history_rows(id)
  local buf = vim.api.nvim_get_current_buf()
  local sc = scope.for_buffer(buf)
  if not sc then return nil, scope.undetermined(utils.get_real_filepath(buf)) end
  return scope.run(sc, rows_here, id)
end

-- The history lines of `id` in the current scope, or why there are none
local function print_history(id)
  local rows, err = rows_here(id)
  if not rows then
    local exists = state.fs().stat(store.events_dir())
    print(exists and tostring(err) or 'No review history yet')
    return
  end
  if #rows == 0 then
    print(id and id ~= '' and ('No history for ' .. id) or 'No review history yet')
    return
  end
  local chunks = {}
  for i, row in ipairs(rows) do
    chunks[i] = { row.text .. (i < #rows and '\n' or '') }
  end
  vim.api.nvim_echo(chunks, true, {})
end

-- Print the event history of comment `id`, or the last 50 events, of the
-- review of the current file (see scope.lua)
function M.history(id)
  local sc = scope.for_command()
  if not sc then return end
  scope.run(sc, print_history, id)
end

return M
