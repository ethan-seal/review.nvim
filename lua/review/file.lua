-- A snapshot read of a file: the bytes of a range together with the stat of
-- the fd they came from, whole or an error. A failed stat or a read that
-- comes back short never passes for the end of the file.
--
-- Requires only vim.uv: log.lua reads through this, and must not require a
-- store module.
local M = {}

local uv = vim.uv or vim.loop

-- The identity of the file `stat` describes, as one string to compare with
-- ==: device, inode, size, and mtime and ctime to the nanosecond. nil for nil.
function M.id(stat)
  if not stat then return nil end
  return string.format('%d:%d:%d:%d.%09d:%d.%09d', stat.dev, stat.ino, stat.size,
    stat.mtime.sec, stat.mtime.nsec, stat.ctime.sec, stat.ctime.nsec)
end

-- The default fs: every file operation the journal's readers and writers
-- make, each taking and returning what the vim.uv.fs_* function of the same
-- name does. Each looks its vim.uv function up when called, so a swapped
-- vim.uv field is used. An fd is opaque: only handed back to the fs that
-- opened it.
-- - lstat(path): stat of the entry itself, a symlink not followed
-- - rmtree(path): removes `path` and, for a directory, everything under it,
--   judging each entry by lstat, so a symlink is unlinked and its target
--   kept. Carries on past an entry it can't remove. true, or nil, the first
--   error and its name
-- - mkdirp(path, mode): mkdir with its missing parents; true, or nil, an
--   error and its name (as uv.fs_mkdir), an existing dir being success
-- - list(dir): the bare names in `dir` (as uv.fs_scandir yields them), or
--   nil, an error and its name
-- - entries(dir): the names in `dir` with their kinds, a list of
--   { name, type }, `type` as uv.fs_scandir_next gives it (nil when the
--   filesystem doesn't say), or nil, an error and its name
-- - flock(fd, op): flock(2) through LuaJIT's FFI (required at each call,
--   so a test's package.preload'ed ffi is reached); true, or false and the
--   errno, read right after the call, before any other can overwrite it
M.disk = {
  stat = function(...) return uv.fs_stat(...) end,
  lstat = function(...) return uv.fs_lstat(...) end,
  open = function(...) return uv.fs_open(...) end,
  fstat = function(...) return uv.fs_fstat(...) end,
  read = function(...) return uv.fs_read(...) end,
  close = function(...) return uv.fs_close(...) end,
  write = function(...) return uv.fs_write(...) end,
  fsync = function(...) return uv.fs_fsync(...) end,
  link = function(...) return uv.fs_link(...) end,
  unlink = function(...) return uv.fs_unlink(...) end,
  mkdir = function(...) return uv.fs_mkdir(...) end,
  rmdir = function(...) return uv.fs_rmdir(...) end,
  rename = function(...) return uv.fs_rename(...) end,
  realpath = function(...) return uv.fs_realpath(...) end,
  fchmod = function(...) return uv.fs_fchmod(...) end,
}

function M.disk.flock(fd, op)
  local ffi = require('ffi')
  if ffi.C.flock(fd, op) == 0 then return true end
  return false, ffi.errno()
end

function M.disk.mkdirp(path, mode)
  local s = uv.fs_stat(path)
  if s then
    if s.type == 'directory' then return true end
    return nil, 'EEXIST: file already exists: ' .. path, 'EEXIST'
  end
  local parent = path:match('^(.+)/[^/]+$')
  if parent and not uv.fs_stat(parent) then
    local ok, err, name = M.disk.mkdirp(parent, mode)
    if not ok then return nil, err, name end
  end
  local ok, err, name = uv.fs_mkdir(path, mode or 493)
  if ok or (name == 'EEXIST' and (uv.fs_stat(path) or {}).type == 'directory') then return true end
  return nil, err, name
end

function M.disk.list(dir)
  local handle, err, name = uv.fs_scandir(dir)
  if not handle then return nil, err, name end
  local out = {}
  while true do
    local n = uv.fs_scandir_next(handle)
    if not n then break end
    out[#out + 1] = n
  end
  return out
end

function M.disk.entries(dir)
  local handle, err, name = uv.fs_scandir(dir)
  if not handle then return nil, err, name end
  local out = {}
  while true do
    local n, kind = uv.fs_scandir_next(handle)
    if not n then break end
    out[#out + 1] = { name = n, type = kind }
  end
  return out
end

function M.disk.rmtree(path)
  local st, err, name = uv.fs_lstat(path)
  if not st then return nil, err, name end
  local first_err, first_name
  local function failed(ok, e, n)
    if not ok and not first_err then first_err, first_name = e, n end
  end
  if st.type == 'directory' then
    local names, lerr, lname = M.disk.list(path)
    failed(names, lerr, lname)
    for _, n in ipairs(names or {}) do failed(M.disk.rmtree(path .. '/' .. n)) end
    failed(uv.fs_rmdir(path))
  else
    failed(uv.fs_unlink(path))
  end
  if first_err then return nil, first_err, first_name end
  return true
end

-- M.id of a stat of `path` by path now through `fs` (default M.disk), or
-- nil when it can't be stat'ed
function M.stat_id(path, fs) return M.id((fs or M.disk).stat(path)) end

-- Bytes [from, upto) of the open `fd` of `fs`, or nil, an error and its
-- libuv name. One read may return fewer bytes than asked (a network
-- filesystem, a signal): it is continued from where it stopped, and end of
-- file before `upto` is an error.
local function read_range(fd, from, upto, fs)
  local parts, pos = {}, from
  while pos < upto do
    local chunk, err, code = fs.read(fd, upto - pos, pos)
    if not chunk then return nil, tostring(err), code end
    if #chunk == 0 then return nil, 'short read' end
    parts[#parts + 1] = chunk
    pos = pos + #chunk
  end
  return table.concat(parts)
end

-- Read bytes [from, upto) of the file at `path` through one fd. `from`
-- defaults to 0; `upto` defaults to the file's size and is clamped to it, so
-- #data is exactly the clamped range (an empty range reads nothing and gives
-- ''). `stat` is the fstat of the fd, taken before any byte is read. All
-- file operations go through `fs` (default M.disk).
-- Returns: { data, from, stat, id (M.id(stat)) }, or nil, an error and a
-- code: the libuv error name (e.g. 'ENOENT') when the OS gave one, or
-- 'ESHORT' when the file is shorter than `from`. Never data with an error,
-- and never data without a stat.
function M.read(path, from, upto, fs)
  fs = fs or M.disk
  from = from or 0
  local fd, err, code = fs.open(path, 'r', 0)
  if not fd then return nil, 'Could not read ' .. path .. ': ' .. tostring(err), code end

  local stat = fs.fstat(fd)
  if not stat then
    fs.close(fd)
    return nil, 'Could not stat ' .. path
  end
  if from > stat.size then
    fs.close(fd)
    return nil, path .. ' is shorter than what was read of it', 'ESHORT'
  end
  upto = math.max(from, math.min(upto or stat.size, stat.size))

  local data, rerr, rcode = read_range(fd, from, upto, fs)
  fs.close(fd)
  if not data then return nil, 'Could not read ' .. path .. ': ' .. rerr, rcode end
  return { data = data, from = from, stat = stat, id = M.id(stat) }
end

return M
