-- The review's journal (docs/journal.md), read into memory: the events
-- replayed through reduce.lua, and where reading got to. It reads, appends
-- to and seals the journal (numbered segments in `events/`). Opening a
-- review is store/migrate.lua's job.
--
-- The state is private: callers get views of it (comments, get, trash,
-- removed) at each use, and never a table to keep or change.
local M = {}

local config = require('quickfix-review.config')
local file = require('quickfix-review.file')
local location = require('quickfix-review.store.location')
local lock = require('quickfix-review.store.lock')
local log = require('quickfix-review.log')
local notify = require('quickfix-review.notify')
local reader = require('quickfix-review.store.reader')
local reduce = require('quickfix-review.reduce')
local segment = require('quickfix-review.store.segment')
local state = require('quickfix-review.store.state')

local function fresh(loc, mode)
  return { key = loc and loc.events, loc = loc, mode = mode }
end

-- This module's state, per store (store/state.lua):
-- reduced: the journal replayed: records as logged, and the trash
-- synced: what `reduced` reflects:
--   { key = the review (loc.events), loc, mode = nil (no journal yet) or
--     'v3', reader (where the journal was read to: a cursor over its
--     segments, store/reader.lua; non-nil exactly when mode is 'v3') }
-- seen: unreadable lines already warned about, by file path and header id,
--   so each is warned about once
-- bad_notified: the error the review is currently refused for, so it is
--   reported once rather than on every read and change
local st = state.slot('journal', function()
  return { reduced = reduce.new(), synced = fresh(nil, nil), seen = {}, bad_notified = nil }
end)

local function seen_lines(path, id)
  local seen = st().seen
  local key = path .. '\0' .. tostring(id)
  seen[key] = seen[key] or {}
  return seen[key]
end

-- Forget the review in memory and start on the one at `loc`, with no
-- journal loaded yet (the next sync loads it)
function M.switch(loc)
  local s = st()
  s.synced = fresh(loc, nil)
  s.reduced = reduce.new()
end

-- The review in memory (loc.events of its location), or nil
function M.key() return st().synced.key end

-- nil (no journal yet) or 'v3'
function M.mode() return st().synced.mode end

function M.refuse(e)
  local s = st()
  if e ~= s.bad_notified then
    s.bad_notified = e
    vim.notify('quickfix-review: ' .. e .. '; the review will not be modified until the file is fixed',
      vim.log.levels.ERROR)
  end
  return false, e
end

-- The review read fine: a later refusal is reported again
function M.clear_refusal() st().bad_notified = nil end

-- Run fn with the review's lock held (store/lock.lua), creating the storage
-- dir first (and, in the repo, seeding local/.gitignore and
-- events/.gitattributes: every writer comes through here). Nested calls on
-- the same review (a sync inside a change) run under the outer lock;
-- another review's lock is taken as usual.
-- `fs` (default file.disk) is the fs its directories, markers and lock
-- files are reached through.
-- Returns: true and fn's two results, or false and the lock error
function M.locked(loc, fn, fs)
  local mk_ok, mk_err = location.mkdir_for(loc.flock, fs)
  if not mk_ok then return false, 'Could not create ' .. vim.fn.fnamemodify(loc.flock, ':h') .. ': ' .. mk_err end
  local seeded, serr = location.seed_markers(loc, fs)
  if not seeded then return false, tostring(serr) end
  -- Through the module table, so tests can wrap lock.with_lock; taken by
  -- the store working now
  local ok, got, a, b = pcall(lock.with_lock, loc, fn, state.current(), fs)
  if not ok then error(got, 0) end
  return got, a, b
end

-- Apply events read from a segment to `state`; `where` names the file,
-- for the duplicate warning
local function apply(state, events, where)
  for _, ev in ipairs(events) do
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
-- `state` and counts them. Returns sink, and a function giving how many
-- events it was handed
local function sink_into(state)
  local count = 0
  local function sink(events, path)
    apply(state, events, path)
    count = count + #events
  end
  return sink, function() return count end
end

-- The headers of the segments of the journal in `events` (a dir), checked:
-- numbered 1..N with no gap, all of one journal_id.
-- Through `fs` (default file.disk).
-- Returns: { segs = { n... }, journal_id }, or nil and an error
function M.inspect(events, fs)
  local segs = segment.list(events, fs)
  if #segs == 0 then return nil, 'no segments in ' .. events end
  local journal_id
  for i, n in ipairs(segs) do
    local path = segment.path(events, n)
    if n ~= i then return nil, string.format('%s is missing (the journal has a gap)', segment.path(events, i)) end
    local h, rerr = log.read_header(path, fs)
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

-- Replay the journal in `events` into a new state, from segment 1,
-- through a reader (store/reader.lua) that is then where the journal was
-- read to. Only reads.
--
-- Property: what is returned (the state) is of
-- the complete lines of exactly the bytes the reader says it has read.
--
-- A replay is up to TRIES tries, each one: inspect (its checks only),
-- reader.new at segment 1, reader.read to the end. A try the journal
-- changed under ('stale') is dropped, and another made.
-- - Rule A, segments are found by reading them. The reader moves on while
--   a next one can be read, never walking inspect's list: a segment created
--   after inspect is read like any other. Each move-on records the sealed
--   segment's stat identity, which reader.read compares later (a git
--   rewrite of a sealed segment reloads the review).
-- - Rule B, a try is kept whole or not at all. Each try builds its own
--   state and reader, and only a try whose reader.read returned true is
--   returned: a stale try's lines are of bytes that no longer exist.
-- Every read goes through `fs` (default file.disk).
-- Returns: { state, reader, journal_id }, or nil and an error
function M.replay(events, fs)
  for _ = 1, TRIES do
    local j, err = M.inspect(events, fs)
    if not j then return nil, err end
    local state = reduce.new()
    local sink = sink_into(state)
    local function seen(path) return seen_lines(path, j.journal_id) end
    -- Through the module table, so tests can wrap reader.new and reader.read
    local R, rerr = reader.new(events, j.journal_id, sink, seen, fs)
    if R == nil then return nil, rerr end
    if R ~= 'stale' then
      local res, perr = reader.read(R, sink)
      if res == nil then return nil, perr end
      if res == true then
        return { state = state, reader = R, journal_id = j.journal_id }
      end
    end
  end
  return nil, events .. ' kept changing while it was read'
end

-- Load the journal at `loc`: the review in memory is taken from a replay
-- of every event that succeeded, and from nothing else. On failure nothing
-- changes. Through `fs` (default file.disk), which later reads keep.
-- Returns: ok, err
function M.load(loc, fs)
  local r, err = M.replay(loc.events, fs)
  if not r then return false, err end
  local s = st()
  s.synced = fresh(loc, 'v3')
  s.synced.reader = r.reader
  s.reduced = r.state
  return true, nil
end

-- Read what was appended since the last read, through the reader
-- (store/reader.lua: reader.read). A file that was replaced, shrank,
-- vanished or was rewritten, or a segment of another journal, means the
-- review must be loaded again (`stale`). On failure nothing changes.
-- Returns: ok, err, changed, stale
function M.read_tail(loc)
  local s = st()
  local synced = s.synced
  if synced.key ~= loc.events or synced.mode ~= 'v3' then return true, nil, false, true end
  local sink, count = sink_into(s.reduced)
  local res, err = reader.read(synced.reader, sink)
  if res == 'stale' then return true, nil, count() > 0, true end
  if not res then return false, err, count() > 0, false end
  return true, nil, count() > 0, false
end

-- The file mode of the review's files: the active file's, so a private
-- review stays private
local function file_mode(fs)
  local R = st().synced.reader
  local stat = R and fs.stat(R.path)
  return stat and bit.band(stat.mode, 511) or 420
end

-- Start the journal at `loc`: segment 1, holding a new header, created
-- complete. Call with the lock held; the next sync loads it. Through `fs`
-- (default file.disk).
-- Returns: 'created', 'exists', or nil and an error
function M.create(loc, fs)
  local tmp_dir, terr = location.ensure_tmp(loc, fs)
  if terr then return nil, terr end
  return segment.create(loc.events, 1, { log.segment_header(log.new_journal_id(), 1) }, nil, tmp_dir, fs)
end

-- Append `events` to the active segment. Call with
-- the lock held, right after a sync: the active segment is then the
-- highest-numbered one. Memory changes only by reading it back (a sync).
-- Through `fs` (default file.disk).
-- Returns: as log.append
function M.append(loc, events, fs)
  fs = fs or file.disk
  local synced = st().synced
  if synced.key ~= loc.events or synced.mode ~= 'v3' then
    return false, 'the review is not loaded'
  end
  local path = synced.reader.path
  -- log.append creates a missing file: never a segment without its header
  if not fs.stat(path) then return false, path .. ' is missing' end
  return log.append(path, events, nil, fs)
end

-- A positive number option, or its default
local function option(name)
  local v = config.options[name]
  if type(v) == 'number' and v > 0 then return v end
  return config.defaults[name]
end

-- Seal the active segment if it has grown past segment_max_bytes: create
-- the next segment (its header only) and move to it.
-- Call with the lock held, right after a sync.
-- A failure is only warned about: every event is already in the journal.
-- Through `fs` (default file.disk).
-- Returns: true if a new segment was started
function M.seal_if_due(loc, fs)
  fs = fs or file.disk
  local synced = st().synced
  if synced.mode ~= 'v3' or synced.key ~= loc.events then return false end
  local R = synced.reader
  local path = R.path
  local stat = fs.stat(path)
  if not stat or stat.size < option('segment_max_bytes') then return false end
  local mode = file_mode(fs)
  local n = R.seg
  local function warn(e)
    vim.notify('quickfix-review: could not seal ' .. path .. ': ' .. tostring(e), vim.log.levels.WARN)
    return false
  end
  -- The sync below hashes segment n as it moves on (store/reader.lua)
  local tmp_dir, terr = location.ensure_tmp(loc, fs)
  if terr then return warn(terr) end
  local created, cerr = segment.create(loc.events, n + 1, { log.segment_header(R.journal_id, n + 1) }, mode,
    tmp_dir, fs)
  if not created then return warn(cerr) end
  local rok, rerr, _, stale = M.read_tail(loc)
  -- The journal changed since the sync (a sealed segment rewritten, see
  -- store/reader.lua): the segment is sealed, and the next sync loads the
  -- review again, so there is nothing to warn about. The stale read changed
  -- nothing, so that sync sees the change again.
  if rok and stale then return false end
  local now = st().synced.reader
  if not rok or not now or now.seg ~= n + 1 then
    return warn(rerr or 'the new segment could not be read')
  end
  return true
end

-- Where the review is read to: { mode, path, seg, offset, journal_id }
function M.position()
  local synced = st().synced
  local R = synced.reader or {}
  return { mode = synced.mode, path = R.path, seg = R.seg, offset = R.offset, journal_id = R.journal_id }
end

-- Test hook: a copy of the reader (store/reader.lua), or nil
function M._reader() return vim.deepcopy(st().synced.reader) end

-- Views of the state. Treat every table returned as read-only.

-- The live comment records, in the order they were added
function M.comments() return st().reduced.comments end

-- The live record with this id, or nil
function M.get(id) return reduce.get(st().reduced, id) end

-- The trashed record with this id, or nil
function M.trashed(id) return st().reduced.trash[id] end

-- The trashed records, by id
function M.trash() return st().reduced.trash end

-- The removals, in the order they were made: { id, op, eid, ts }...
function M.removed() return st().reduced.removed end

-- The old project roots of the review (rebase events, see reduce.lua), or
-- nil for a state from before them
function M.rebases() return st().reduced.rebases end

return M
