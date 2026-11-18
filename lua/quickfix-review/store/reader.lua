-- A reader of a v3 journal (docs/journal.md): a cursor over its segments,
-- and the checking of a file against what was read of it. The cursor is
-- the segment it is in, how far it has read it, and what it saw there:
-- { events (the events dir), journal_id, seg, path (segment seg's file),
--   ino (its inode, as read), offset and lines (how far it was read: the
--   byte after the last complete line, and how many lines precede it),
--   tail (the last TAIL_BYTES bytes before offset, as read: a file
--   rewritten in place under the same inode no longer has them there),
--   sealed (the { size, sha } of each segment before seg, by number, over
--   its whole file as its bytes were read into the state: what a checkpoint
--   records, see store/checkpoint.lua; a step that moves on adds `id`,
--   the file.id of the read it hashed), seen (seen(path): the table of
--   unreadable lines already warned about in `path`, see log.parse) }
-- M.new makes one where a load starts (at a checkpoint, or segment 1), and
-- M.read brings it up to date. Only this module assigns a reader's fields.
local M = {}

-- Through the module table, so tests can wrap file.read
local file = require('quickfix-review.file')
local log = require('quickfix-review.log')
local segment = require('quickfix-review.store.segment')

-- How many bytes before the read position are kept to tell a segment
-- rewritten in place (a git checkout can reuse the inode) from one appended to
M.TAIL_BYTES = 256

-- The last TAIL_BYTES bytes of `data` up to and including its byte `upto`
-- (1-based; fewer near its start)
local function tail_of(data, upto)
  return data:sub(math.max(1, upto - M.TAIL_BYTES + 1), upto)
end

-- Whether `snap` (a file.read of R.path from snap.from to its end) is the
-- file R read: the same inode, no shorter than R.offset, and the same
-- TAIL_BYTES before it. snap.from must be at most R.offset - #R.tail.
local function matches(R, snap)
  if snap.stat.ino ~= R.ino then return false end
  local upto = R.offset - snap.from
  if #snap.data < upto then return false end
  return tail_of(snap.data, upto) == R.tail
end

-- The events of the complete lines of `snap` (a read of `path` from
-- snap.from) past byte `from`, the line number `lines` precedes, or nil
-- and an error (log.parse)
local function parse(R, snap, path, from, lines)
  return log.parse(snap.data:sub(from - snap.from + 1), from, lines, R.seen(path), path)
end

-- A reader of the journal `journal_id` in `events` (a dir), started where
-- a load starts, the lines it reads there handed to sink(events, path,
-- from, to) (see read). With `at`, a checkpoint that checkpoint.verify
-- accepted, it starts at the checkpoint and takes the lines after it from
-- at.snap, the one read of its segment the prefix hash was checked on: no
-- other read is made. With `at` nil it starts at segment 1, from one read
-- of it whose header must be of journal_id. Either way as a step does:
-- checked and parsed, then the fields set, then sink called. `seen`
-- (optional) is the reader's seen; it defaults to warning every time.
-- Returns: the reader; 'stale' (segment 1 missing or of another journal:
-- the journal changed since it was inspected); or nil and an error
function M.new(events, journal_id, at, sink, seen)
  local R = { events = events, journal_id = journal_id, seen = seen or function() return nil end, sealed = {} }
  local seg, snap, from, lines
  if at then
    seg, snap, from, lines = at.seg, at.snap, at.offset, at.lines
  else
    seg, from, lines = 1, 0, 0
    local err, code
    snap, err, code = file.read(segment.path(events, 1))
    if not snap then
      if code == 'ENOENT' then return 'stale' end
      return nil, err
    end
    local h = log.header_of(snap.data)
    if not h or h.journal_id ~= journal_id then return 'stale' end
  end
  local path = segment.path(events, seg)
  local res, perr = parse(R, snap, path, from, lines)
  if not res then return nil, perr end
  if at then
    for n, h in pairs(at.sealed) do R.sealed[n] = h end
  end
  R.seg, R.path, R.ino, R.offset, R.lines = seg, path, snap.stat.ino, res.offset, res.lines
  R.tail = tail_of(snap.data, res.offset - snap.from)
  sink(res.events, path, from, res.offset)
  return R
end

-- A step that reads the rest of the current segment (no next one exists).
-- Assigns nothing.
-- Returns: what it would change (see read); 'done' when there is no
-- complete new line; 'stale'; or nil and an error
local function rest_step(R)
  local k = math.min(R.offset, M.TAIL_BYTES)
  local snap, err, code = file.read(R.path, R.offset - k)
  if not snap then
    -- Gone, or shorter than what was read of it
    if code == 'ENOENT' or code == 'ESHORT' then return 'stale' end
    return nil, err
  end
  if not matches(R, snap) then return 'stale' end
  local res, perr = parse(R, snap, R.path, R.offset, R.lines)
  if not res then return nil, perr end
  if res.offset == R.offset then return 'done' end
  return {
    seg = R.seg, path = R.path, ino = R.ino, offset = res.offset, lines = res.lines,
    tail = tail_of(snap.data, res.offset - snap.from),
    sinks = { { res.events, R.path, R.offset, res.offset } },
  }
end

-- A step that reads the current segment whole, its next one (`next_path`,
-- read as `nsnap`) having been read first, and moves on to it. Assigns
-- nothing; any failure is 'stale'.
-- Returns: what it would change (see read), or 'stale'
local function move_on_step(R, next_path, nsnap)
  -- Created complete (see segment.create): no header is another journal's
  local h = log.header_of(nsnap.data)
  if not h or h.journal_id ~= R.journal_id then return 'stale' end
  local snap = file.read(R.path)
  if not snap or not matches(R, snap) then return 'stale' end
  local res = parse(R, snap, R.path, R.offset, R.lines)
  -- A header this version can't read: the load says so
  local nres = res and parse(R, nsnap, next_path, 0, 0)
  if not nres then return 'stale' end
  local sha = segment.sha(snap.data)
  return {
    seg = R.seg + 1, path = next_path, ino = nsnap.stat.ino, offset = nres.offset, lines = nres.lines,
    tail = tail_of(nsnap.data, nres.offset),
    -- Missing when it can't be hashed: no checkpoint is written then
    sealed_seg = R.seg, sealed = sha and { size = #snap.data, sha = sha, id = snap.id } or nil,
    sinks = { { res.events, R.path, R.offset, res.offset }, { nres.events, next_path, 0, nres.offset } },
  }
end

-- One step, assigning nothing: a move-on step when the next segment can be
-- read, else a rest step. Its third value is 'next' when the next segment
-- may exist (an error other than ENOENT reading it).
local function look(R)
  local next_path = segment.path(R.events, R.seg + 1)
  local nsnap, err, code = file.read(next_path)
  if nsnap then return move_on_step(R, next_path, nsnap) end
  if code ~= 'ENOENT' then return nil, err, 'next' end
  return rest_step(R)
end

-- Move R to where step `s` read to: the only assignments to a reader's
-- fields outside M.new
local function commit(R, s)
  if s.sealed_seg then R.sealed[s.sealed_seg] = s.sealed end
  R.seg, R.path, R.ino, R.offset, R.lines, R.tail = s.seg, s.path, s.ino, s.offset, s.lines, s.tail
end

-- Bring R up to date: move it to the end of the journal, handing each new
-- event to sink(events, path, from, to) (the events of bytes [from, to) of
-- the segment at `path`). Whether anything was read, the caller learns
-- from sink.
--
-- Property: after a call that does not return 'stale', the events sunk
-- since R was made are exactly those in the bytes R says it has read.
--
-- It works in steps. A step reads the rest of the current segment, or, when
-- the next segment exists, reads the current one whole and moves on to the
-- next; then R moves and sink is called. The loop stops at a step with no
-- complete new line, so a torn last line cannot loop.
-- - Rule A, a step looks once. All a step keeps (the inode, the tail, the
--   events, a sealed segment's size, hash and stat identity) comes from its
--   own reads, one file.read (one fd) per file: whatever git does to a
--   path, R and the events sunk describe the same file.
-- - Rule B, check, then change. A step checks its reads against R (the same
--   inode, not shorter, the same TAIL_BYTES before R.offset) and parses
--   them before R moves, and sink is called last, so a failed step changes
--   nothing. A failed check is 'stale': the files no longer are the ones R
--   read.
-- - Rule C, next segment first. A step reads segment n+1 before reading n
--   whole. The plugin appends to n only while n+1 doesn't exist (see
--   sync.mutate_at), so that read holds every line of n. A step that finds
--   n+1 and then fails is 'stale', so a change loads the review again rather
--   than appending to n.
-- After a step has moved R, a later 'stale', or an error reading the next
-- segment, ends the call 'stale'; any other error ends it true, so what was
-- read is shown (the next call meets the error again). Before any step
-- moved R, an error is returned as it is.
-- Returns: true; 'stale' (R no longer matches the files: load the review
-- again); or nil and an error
function M.read(R, sink)
  local moved = false
  while true do
    local s, err, where = look(R)
    if s == 'done' then return true end
    if s == 'stale' then return 'stale' end
    if s == nil then
      if not moved then return nil, err end
      if where == 'next' then return 'stale' end
      return true
    end
    commit(R, s)
    moved = true
    for _, b in ipairs(s.sinks) do sink(b[1], b[2], b[3], b[4]) end
  end
end

-- The current segment as read into the state, for a checkpoint at the
-- reader's position: the sha256 of its bytes up to it and the hashes those
-- name, read through one fd that must still be the file read (its inode,
-- and no shorter), so the hash is of the bytes the state came from
-- Returns: prefix_sha, refs; or nil and an error
function M.prefix(R)
  local data, st = segment.read_fd(R.path, R.offset)
  if not data then return nil, st end
  if st.ino ~= R.ino or #data ~= R.offset then return nil, R.path .. ' was replaced' end
  -- Rewritten in place: these are not the bytes the state came from
  if data:sub(-M.TAIL_BYTES) ~= R.tail then return nil, R.path .. ' was rewritten' end
  local sha = segment.sha(data)
  if not sha then return nil, 'could not hash ' .. R.path end
  return sha, segment.refs_of(data)
end

return M
