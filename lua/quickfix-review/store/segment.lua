-- The files of a v3 journal (docs/journal.md#layout): the numbered event
-- segments in `events/` (000001.jsonl, ...), their `.refs` sidecars, and the
-- durable writes the journal's derived files (refs, checkpoints) are made
-- with. No state: every function takes paths.
--
-- A segment file is never renamed, rewritten or truncated once it exists:
-- it is created complete (a temp file outside `events/`, hard-linked into
-- place, so a reader never sees it without its header) and only ever
-- appended to (log.append) while it is the highest-numbered one.
local M = {}

local file = require('quickfix-review.file')

local uv = vim.uv or vim.loop

-- Every 64-hex run: a snapshot sha (see store/maintenance.lua gc)
M.SHA_RUN = '%f[%x]' .. ('%x'):rep(64) .. '%f[^%x]'

-- The file name of segment `n`: zero-padded, so names sort by position
function M.name(n) return string.format('%06d.jsonl', n) end

function M.path(dir, n) return dir .. '/' .. M.name(n) end

function M.refs_path(dir, n) return dir .. '/' .. string.format('%06d.refs', n) end

-- The segment numbers in `dir`, ascending (empty when it is missing)
function M.list(dir)
  local out = {}
  local handle = uv.fs_scandir(dir)
  while handle do
    local name = uv.fs_scandir_next(handle)
    if not name then break end
    local n = name:match('^(%d%d%d%d%d%d+)%.jsonl$')
    if n then table.insert(out, tonumber(n)) end
  end
  table.sort(out)
  return out
end

-- fsync the directory `dir`, so a rename or link in it is durable. Not
-- every platform can open a directory: a failure is ignored.
function M.fsync_dir(dir)
  local fd = uv.fs_open(dir, 'r', 0)
  if not fd then return end
  pcall(uv.fs_fsync, fd)
  uv.fs_close(fd)
end

-- Write `str` to a new file at `path` (a temp name, which must not exist),
-- with `mode`, and fsync it
-- Returns: ok, err
local function write_new(path, str, mode)
  local fd, err = uv.fs_open(path, 'wx', mode or 420)
  if not fd then return false, err end
  local n, werr = uv.fs_write(fd, str, 0)
  if n ~= #str then
    uv.fs_close(fd)
    os.remove(path)
    return false, werr or string.format('short write (%d of %d bytes)', n or 0, #str)
  end
  local synced, serr = uv.fs_fsync(fd)
  uv.fs_close(fd)
  if not synced then
    os.remove(path)
    return false, serr
  end
  return true, nil
end

-- The temp name for a write to `path`: `<path>.tmp.<pid>`, or, with
-- `tmp_dir` (an in-repo review's local/tmp), `<tmp_dir>/<name>.tmp.<pid>`
local function tmp_for(path, tmp_dir)
  if not tmp_dir then return path .. '.tmp.' .. uv.os_getpid() end
  return tmp_dir .. '/' .. vim.fn.fnamemodify(path, ':t') .. '.tmp.' .. uv.os_getpid()
end
M.tmp_for = tmp_for

-- Write `str` to `path` durably: to a temp file (see tmp_for), fsync'ed,
-- renamed into place, and the directory (and `tmp_dir`, when given)
-- fsync'ed. A reader sees the old file or the new one, never a part.
-- Returns: ok, err
function M.durable_write(path, str, mode, tmp_dir)
  local tmp = tmp_for(path, tmp_dir)
  os.remove(tmp)
  local ok, err = write_new(tmp, str, mode)
  if not ok then return false, err end
  local renamed, rerr = uv.fs_rename(tmp, path)
  if not renamed then
    os.remove(tmp)
    return false, rerr
  end
  M.fsync_dir(vim.fn.fnamemodify(path, ':h'))
  if tmp_dir then M.fsync_dir(tmp_dir) end
  return true, nil
end

-- Create segment `n` in `dir` holding `events` (its header first), with
-- `mode`: written to a temp file beside `dir` (never inside it, where a
-- reader could take it for a segment), or in `tmp_dir` when given,
-- fsync'ed, then hard-linked to its name, which fails if it exists (as
-- O_EXCL would), and the dir fsync'ed.
-- Returns: 'created', 'exists' (nothing written), or nil and an error
function M.create(dir, n, events, mode, tmp_dir)
  local parts = {}
  for i, ev in ipairs(events) do
    local ok, line = pcall(vim.json.encode, ev)
    if not ok then return nil, 'could not encode a ' .. tostring(ev.op) .. ' event' end
    parts[i] = line .. '\n'
  end
  if vim.fn.isdirectory(dir) == 0 then
    local ok = pcall(vim.fn.mkdir, dir, 'p')
    if not ok or vim.fn.isdirectory(dir) == 0 then return nil, 'Could not create ' .. dir end
  end
  local tmp = tmp_dir and (tmp_dir .. '/' .. vim.fn.fnamemodify(dir, ':t') .. '.tmp.' .. uv.os_getpid())
    or (dir .. '.tmp.' .. uv.os_getpid())
  local res, err = M.create_file(M.path(dir, n), table.concat(parts), mode, tmp)
  if res == 'created' then
    M.fsync_dir(vim.fn.fnamemodify(dir, ':h'))
    if tmp_dir then M.fsync_dir(tmp_dir) end
  end
  return res, err
end

-- Create `path` holding `str`, with `mode`, never replacing it: written to
-- `tmp` (default `<path>.tmp.<pid>`), fsync'ed, hard-linked to `path`
-- (which fails if it exists, as O_EXCL would, but never shows a partial
-- file), and `path`'s dir fsync'ed.
-- Returns: 'created', 'exists' (nothing written), or nil and an error
function M.create_file(path, str, mode, tmp)
  tmp = tmp or (path .. '.tmp.' .. uv.os_getpid())
  os.remove(tmp)
  local ok, err = write_new(tmp, str, mode)
  if not ok then return nil, 'Could not write ' .. tmp .. ': ' .. tostring(err) end
  local linked, lerr, lname = uv.fs_link(tmp, path)
  os.remove(tmp)
  if not linked then
    if lname == 'EEXIST' then return 'exists' end
    return nil, 'Could not create ' .. path .. ': ' .. tostring(lerr)
  end
  M.fsync_dir(vim.fn.fnamemodify(path, ':h'))
  return 'created'
end

-- The snapshot hashes the lines of `data` after its first (the header)
-- name, up to byte `upto` (default all): a sorted list
function M.refs_of(data, upto)
  if upto then data = data:sub(1, upto) end
  local nl = data:find('\n', 1, true)
  local set = {}
  if nl then
    for sha in data:sub(nl + 1):gmatch(M.SHA_RUN) do set[sha:lower()] = true end
  end
  local out = vim.tbl_keys(set)
  table.sort(out)
  return out
end

-- The sha256 of `data` (hex), or nil if it can't be hashed
function M.sha(data)
  local ok, sha = pcall(vim.fn.sha256, data)
  if not ok or type(sha) ~= 'string' or #sha ~= 64 then return nil end
  return sha
end

-- The bytes of `path` and the stat of the file they came from, read
-- through one fd (so the two describe the same file), up to `upto` bytes
-- (default all; a shorter file gives all it has): a snapshot read
-- (file.read), so the bytes are whole or it is an error
-- Returns: data, stat, or nil and an error
function M.read_fd(path, upto)
  local snap, err = file.read(path, 0, upto)
  if not snap then return nil, err end
  return snap.data, snap.stat
end

-- An observer of the sealed segments in `dir`: one operation's memo of
-- their content hashes (a replay, one GC), so each is read at most once in
-- it while it is unchanged. Returns observe, remember:
-- - observe(n): { size, sha, id } of the whole file of segment `n`, where
--   `id` is the file.id of the read the sha was taken from (snap.id), or
--   nil and an error. A remembered entry is answered without a read only
--   while file.stat_id(path) is its id; else the segment is read, hashed and
--   the entry replaced.
-- - remember(n, snap, sha): record a whole-file read of segment `n`
--   (file.read) that its caller already hashed as `sha`.
-- Every field of the id counts, so only the whole id is compared: the size,
-- as a rewrite (a git checkout of an in-repo journal) can keep it; the
-- inode, as git can be given the same inode number back; the mtime and
-- ctime, as an mtime can be set back (the ctime then still moves). Never
-- keep an observer past one operation: within one the identity check makes
-- reuse safe, across them it only saves a read nobody needs.
function M.observer(dir)
  local memo = {}
  local function remember(n, snap, sha)
    local e = { size = #snap.data, sha = sha, id = snap.id }
    memo[n] = e
    return e
  end
  local function observe(n)
    local path = M.path(dir, n)
    local e = memo[n]
    if e and file.stat_id(path) == e.id then return e end
    local snap, err = file.read(path)
    if not snap then return nil, err end
    local sha = M.sha(snap.data)
    if not sha then return nil, 'Could not hash ' .. path end
    return remember(n, snap, sha)
  end
  return observe, remember
end

-- The `.refs` sidecar of a sealed segment whose bytes are `data`:
-- {"sha": <sha256 of data>, "refs": [<hashes it names>...]} and a newline
-- Returns: the JSON, and { size, sha } of data; or nil and an error
function M.encode_refs(data)
  local sha = M.sha(data)
  if not sha then return nil, 'could not hash the segment' end
  return vim.json.encode({ sha = sha, refs = M.refs_of(data) }) .. '\n', { size = #data, sha = sha }
end

-- Write the `.refs` sidecar of segment `n` in `events` (see encode_refs)
-- into the dir `refs` (loc.refs: events/ itself, except in the repo),
-- durably. Derived: a missing one, or one whose sha is not the segment's,
-- is rebuilt (store/maintenance.lua).
-- Returns: ok, err, and { size, sha } of the segment as hashed
function M.write_refs(events, refs, n, mode)
  local data, rerr = M.read_fd(M.path(events, n))
  if not data then return false, rerr end
  local encoded, hash = M.encode_refs(data)
  if not encoded then return false, hash end
  if vim.fn.isdirectory(refs) == 0 then
    pcall(vim.fn.mkdir, refs, 'p')
    if vim.fn.isdirectory(refs) == 0 then return false, 'Could not create ' .. refs end
  end
  local ok, err = M.durable_write(M.refs_path(refs, n), encoded, mode)
  if not ok then return false, err end
  return true, nil, hash
end

return M
