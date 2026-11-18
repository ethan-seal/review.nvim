-- A reader of a v3 journal (docs/journal.md): a cursor over its segments,
-- and the checking of a file against what was read of it. The cursor is
-- the segment it is in, how far it has read it, and what it saw there:
-- { events (the events dir), journal_id, seg, path (segment seg's file),
--   ino (its inode, as read), offset and lines (how far it was read: the
--   byte after the last complete line, and how many lines precede it),
--   tail (the last TAIL_BYTES bytes before offset, as read: a file
--   rewritten in place under the same inode no longer has them there),
--   stretches (a list of { from, to, sha }: the sha256 of each stretch of
--   bytes [from, to) of segment seg as read, tiling [0, offset): what a
--   move-on and M.prefix check the whole read against before hashing it),
--   sealed (the { size, sha } of each segment before seg, by number, over
--   its whole file as its bytes were read into the state: what a checkpoint
--   records, see store/checkpoint.lua; and `id`, the file.id of the read
--   whose bytes were checked and hashed: checkpoint.verify's at a load, a
--   move-on's after; sha is nil when it could not be hashed), seen (seen(path): the table of
--   unreadable lines already warned about in `path`, see log.parse) }
-- M.new makes one where a load starts (at a checkpoint, or segment 1), and
-- M.read brings it up to date; M.prefix, once its checks pass, replaces
-- the stretches with one over the same bytes. Only this module assigns a
-- reader's fields.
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

-- The stretch [from, to) of a segment, hashed from `snap` (a read of it
-- from snap.from <= from), or nil when the hash can't be taken
local function stretch(snap, from, to)
  local sha = segment.sha(snap.data:sub(from - snap.from + 1, to - snap.from))
  if not sha then return nil end
  return { from = from, to = to, sha = sha }
end

-- Whether every stretch of R is the bytes of `data` (segment seg read
-- from 0) at its place: no byte read has been rewritten
local function stretches_match(R, data)
  for _, st in ipairs(R.stretches) do
    if segment.sha(data:sub(st.from + 1, st.to)) ~= st.sha then return false end
  end
  return true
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
-- The first stretch at a checkpoint is the prefix verify matched.
-- Returns: the reader; 'stale' (segment 1 missing or of another journal:
-- the journal changed since it was inspected, or a stretch could not be
-- hashed); or nil and an error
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
  local stretches = {}
  if at then table.insert(stretches, { from = 0, to = at.offset, sha = at.prefix_sha }) end
  if res.offset > from then
    local st = stretch(snap, from, res.offset)
    if not st then return 'stale' end
    table.insert(stretches, st)
  end
  if at then
    for n, h in pairs(at.sealed) do R.sealed[n] = h end
  end
  R.seg, R.path, R.ino, R.offset, R.lines = seg, path, snap.stat.ino, res.offset, res.lines
  R.stretches = stretches
  R.tail = tail_of(snap.data, res.offset - snap.from)
  sink(res.events, path, from, res.offset)
  return R
end

-- A step that reads the rest of the current segment (no next one exists).
-- Assigns nothing. It checks only the tail, not the stretches: that would
-- hash the whole segment on every sync.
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
  local st = stretch(snap, R.offset, res.offset)
  if not st then return 'stale' end
  return {
    seg = R.seg, path = R.path, ino = R.ino, offset = res.offset, lines = res.lines,
    tail = tail_of(snap.data, res.offset - snap.from), stretch = st,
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
  -- Rule 3: a byte read rewritten in place, even before the tail, and the
  -- hash below would pair the new bytes with the old events
  if not stretches_match(R, snap.data) then return 'stale' end
  local res = parse(R, snap, R.path, R.offset, R.lines)
  -- A header this version can't read: the load says so
  local nres = res and parse(R, nsnap, next_path, 0, 0)
  if not nres then return 'stale' end
  local nst = stretch(nsnap, 0, nres.offset)
  if not nst then return 'stale' end
  local sha = segment.sha(snap.data)
  return {
    seg = R.seg + 1, path = next_path, ino = nsnap.stat.ino, offset = nres.offset, lines = nres.lines,
    tail = tail_of(nsnap.data, nres.offset), stretches = { nst },
    -- sha nil when it can't be hashed: no checkpoint is written then
    -- (checkpoint.encode), but the id is kept for sealed_changed
    sealed_seg = R.seg, sealed = { size = #snap.data, sha = sha, id = snap.id },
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
-- fields outside M.new, but for M.prefix's to its stretches
local function commit(R, s)
  if s.sealed_seg then R.sealed[s.sealed_seg] = s.sealed end
  if s.stretches then
    R.stretches = s.stretches
  else
    table.insert(R.stretches, s.stretch)
  end
  R.seg, R.path, R.ino, R.offset, R.lines, R.tail = s.seg, s.path, s.ino, s.offset, s.lines, s.tail
end

-- Whether a sealed segment (one below R.seg) is no longer the file R read:
-- its stat identity (file.stat_id: device, inode, size, mtime and ctime)
-- differs from the one R recorded for it, or it is missing. One fs_stat
-- per sealed segment; no segment is read or hashed, as a sync runs on
-- focus, CursorHold and BufEnter.
--
-- Property: after a sealed segment is rewritten (a git merge, checkout,
-- reset or stash pop, or an edit in place), the next M.read is 'stale', so
-- the next sync loads the review again. It assumes a rewrite changes the
-- size, the inode number or the ctime: git can give the same inode number
-- back, and a tool can set the mtime back, but the ctime still moves.
-- - Rule A, the identity is of the bytes checked. Each recorded id is the
--   fstat of the read whose bytes were checked against the review
--   (checkpoint.verify's at a load, a move-on's after), taken before any
--   byte of it was read (file.read). A change before that read fails its
--   check; a change after it changes the identity.
-- - Rule B, compare first. M.read runs this before its first step reads
--   anything, and every sync that does not reload outright calls M.read
--   (journal.read_tail): a change during a sync is seen by the next.
-- - Rule C, a stale answer changes nothing. This assigns nothing and sinks
--   nothing, so after a failed reload, or a stale read when sealing, the
--   next call compares again.
-- Not covered: a rewrite that leaves every stat field equal (the same size,
-- within one timestamp tick, or a filesystem without a real change time).
local function sealed_changed(R)
  for n = 1, R.seg - 1 do
    local e = R.sealed[n]
    if not e or file.stat_id(segment.path(R.events, n)) ~= e.id then return true end
  end
  return false
end

-- Bring R up to date: move it to the end of the journal, handing each new
-- event to sink(events, path, from, to) (the events of bytes [from, to) of
-- the segment at `path`). Whether anything was read, the caller learns
-- from sink.
--
-- Property: after a call that does not return 'stale', the events sunk
-- since R was made are exactly those in the bytes R says it has read. And
-- a hash goes into a checkpoint (M.prefix), or is kept for a sealed
-- segment (a move-on), only when it is of the bytes whose lines are the
-- comments shown.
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
--   inode, not shorter, the same TAIL_BYTES before R.offset; a move-on also
--   every stretch, Rule 3) and parses them before R moves, and sink is
--   called last, so a failed step changes nothing. A failed check is
--   'stale': the files no longer are the ones R read.
-- - Rule C, next segment first. A step reads segment n+1 before reading n
--   whole. The plugin appends to n only while n+1 doesn't exist (see
--   sync.mutate_at), so that read holds every line of n. A step that finds
--   n+1 and then fails is 'stale', so a change loads the review again rather
--   than appending to n.
-- The stretches carry Rule B past the tail, for the reads that are hashed:
-- - Rule 1, the stretches tile the segment up to the position. Each starts
--   where the last ended (a rest step adds [R.offset, its offset)); prefix
--   replaces them with one over the same range; a move-on starts again at 0
--   of the next segment. No byte read is outside a stretch.
-- - Rule 2, a stretch is of bytes applied. Its hash is cut from the read its
--   events were parsed from, or is a prefix that a checkpoint's
--   verification or prefix just matched. One that can't be hashed is
--   'stale'.
-- - Rule 3, check before recording. The move-on and prefix compare every
--   stretch with the read they are about to hash, and record nothing on a
--   mismatch.
-- After a step has moved R, a later 'stale', or an error reading the next
-- segment, ends the call 'stale'; any other error ends it true, so what was
-- read is shown (the next call meets the error again). Before any step
-- moved R, an error is returned as it is.
-- A sealed segment whose stat identity changed is 'stale' before any step
-- (sealed_changed).
-- Returns: true; 'stale' (R no longer matches the files: load the review
-- again); or nil and an error
function M.read(R, sink)
  -- Before any step reads (sealed_changed, Rule B)
  if sealed_changed(R) then return 'stale' end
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
-- no shorter, and every stretch the same: Rule 3), so the hash is of the
-- bytes the state came from. Not a pure query: once every check passes it
-- replaces R's stretches with one over [0, R.offset), so their number stays
-- bounded.
-- Returns: prefix_sha, refs; or nil and an error
function M.prefix(R)
  local data, st = segment.read_fd(R.path, R.offset)
  if not data then return nil, st end
  if st.ino ~= R.ino or #data ~= R.offset then return nil, R.path .. ' was replaced' end
  -- Rewritten in place: these are not the bytes the state came from
  if data:sub(-M.TAIL_BYTES) ~= R.tail then return nil, R.path .. ' was rewritten' end
  if not stretches_match(R, data) then return nil, R.path .. ' was rewritten' end
  local sha = segment.sha(data)
  if not sha then return nil, 'could not hash ' .. R.path end
  R.stretches = { { from = 0, to = R.offset, sha = sha } }
  return sha, segment.refs_of(data)
end

return M
