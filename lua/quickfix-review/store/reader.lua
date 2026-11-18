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
--   records, see store/checkpoint.lua) }
-- Only this module assigns a reader's fields.
local M = {}

local segment = require('quickfix-review.store.segment')

-- How many bytes before the read position are kept to tell a segment
-- rewritten in place (a git checkout can reuse the inode) from one appended to
M.TAIL_BYTES = 256

-- A reader at the position `f` names: { events, journal_id, seg, path,
-- ino, offset, lines, tail, sealed } (sealed is copied). A tail that could
-- not be read (nil, with offset past the file's start) gives no reader: the
-- position names bytes nobody saw.
-- Returns: the reader, or nil and 'stale'
function M.new(f)
  if f.tail == nil and (f.offset or 0) > 0 then return nil, 'stale' end
  local sealed = {}
  for n, h in pairs(f.sealed or {}) do sealed[n] = h end
  return {
    events = f.events, journal_id = f.journal_id,
    seg = f.seg, path = f.path, ino = f.ino, offset = f.offset, lines = f.lines,
    tail = f.tail or '', sealed = sealed,
  }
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
