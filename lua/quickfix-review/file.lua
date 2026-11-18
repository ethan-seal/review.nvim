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

-- M.id of a stat of `path` by path now, or nil when it can't be stat'ed
function M.stat_id(path) return M.id(uv.fs_stat(path)) end

-- Bytes [from, upto) of the open `fd`, or nil, an error and its libuv name.
-- One fs_read may return fewer bytes than asked (a network filesystem, a
-- signal): it is continued from where it stopped, and end of file before
-- `upto` is an error.
local function read_range(fd, from, upto)
  local parts, pos = {}, from
  while pos < upto do
    local chunk, err, code = uv.fs_read(fd, upto - pos, pos)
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
-- ''). `stat` is the fstat of the fd, taken before any byte is read.
-- Returns: { data, from, stat, id (M.id(stat)) }, or nil, an error and a
-- code: the libuv error name (e.g. 'ENOENT') when the OS gave one, or
-- 'ESHORT' when the file is shorter than `from`. Never data with an error,
-- and never data without a stat.
function M.read(path, from, upto)
  from = from or 0
  local fd, err, code = uv.fs_open(path, 'r', 0)
  if not fd then return nil, 'Could not read ' .. path .. ': ' .. tostring(err), code end

  local stat = uv.fs_fstat(fd)
  if not stat then
    uv.fs_close(fd)
    return nil, 'Could not stat ' .. path
  end
  if from > stat.size then
    uv.fs_close(fd)
    return nil, path .. ' is shorter than what was read of it', 'ESHORT'
  end
  upto = math.max(from, math.min(upto or stat.size, stat.size))

  local data, rerr, rcode = read_range(fd, from, upto)
  uv.fs_close(fd)
  if not data then return nil, 'Could not read ' .. path .. ': ' .. rerr, rcode end
  return { data = data, from = from, stat = stat, id = M.id(stat) }
end

return M
