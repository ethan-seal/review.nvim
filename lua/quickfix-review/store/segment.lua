-- The files of a v3 journal (docs/journal.md#layout): the numbered event
-- segments in `events/` (000001.jsonl, ...) and the durable creates they
-- are made with. No state: every function takes paths.
--
-- A segment file is never renamed, rewritten or truncated once it exists:
-- it is created complete (a temp file outside `events/`, hard-linked into
-- place, so a reader never sees it without its header) and only ever
-- appended to (log.append) while it is the highest-numbered one.
local M = {}

local uv = vim.uv or vim.loop
local state = require('quickfix-review.store.state')

-- The file name of segment `n`: zero-padded, so names sort by position
function M.name(n) return string.format('%06d.jsonl', n) end

function M.path(dir, n) return dir .. '/' .. M.name(n) end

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
  if not tmp_dir then return path .. '.tmp.' .. state.pid() end
  return tmp_dir .. '/' .. vim.fn.fnamemodify(path, ':t') .. '.tmp.' .. state.pid()
end
M.tmp_for = tmp_for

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
  local tmp = tmp_dir and (tmp_dir .. '/' .. vim.fn.fnamemodify(dir, ':t') .. '.tmp.' .. state.pid())
    or (dir .. '.tmp.' .. state.pid())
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
  tmp = tmp or (path .. '.tmp.' .. state.pid())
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

-- The sha256 of `data` (hex), or nil if it can't be hashed
function M.sha(data)
  local ok, sha = pcall(vim.fn.sha256, data)
  if not ok or type(sha) ~= 'string' or #sha ~= 64 then return nil end
  return sha
end

return M
