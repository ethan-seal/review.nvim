-- The files of a v3 journal (docs/journal.md#layout): the numbered event
-- segments in `events/` (000001.jsonl, ...) and the durable creates they
-- are made with. No state: every function takes paths.
--
-- A segment file is never renamed, rewritten or truncated once it exists:
-- it is created complete (a temp file outside `events/`, hard-linked into
-- place, so a reader never sees it without its header) and only ever
-- appended to (log.append) while it is the highest-numbered one.
--
-- Every file operation goes through an `fs` argument (default file.disk).
local M = {}

local file = require('quickfix-review.file')
local state = require('quickfix-review.store.state')

-- The file name of segment `n`: zero-padded, so names sort by position
function M.name(n) return string.format('%06d.jsonl', n) end

function M.path(dir, n) return dir .. '/' .. M.name(n) end

-- The segment numbers in `dir`, ascending (empty when it is missing)
function M.list(dir, fs)
  local out = {}
  for _, name in ipairs((fs or file.disk).list(dir) or {}) do
    local n = name:match('^(%d%d%d%d%d%d+)%.jsonl$')
    if n then table.insert(out, tonumber(n)) end
  end
  table.sort(out)
  return out
end

-- fsync the directory `dir`, so a rename or link in it is durable. Not
-- every platform can open a directory: a failure is ignored.
function M.fsync_dir(dir, fs)
  fs = fs or file.disk
  local fd = fs.open(dir, 'r', 0)
  if not fd then return end
  pcall(fs.fsync, fd)
  fs.close(fd)
end

-- Whether `path` is a directory, through `fs`
function M.is_dir(path, fs)
  local s = (fs or file.disk).stat(path)
  return s ~= nil and s.type == 'directory'
end

-- Make the directory `dir` and its parents unless it is one, through `fs`,
-- and make each one made durable: the parent of every directory created is
-- fsync'ed, from the first ancestor that already existed down. (A directory
-- entry is durable only once its directory is fsync'ed; the one that would
-- vanish is the topmost new one, in a directory that existed before.)
-- Returns: ok, err
function M.ensure_dir(dir, fs)
  fs = fs or file.disk
  if M.is_dir(dir, fs) then return true, nil end
  -- `dir` and each missing ancestor, deepest first; `top` is the first
  -- ancestor that exists
  local missing, top = {}, dir
  while not M.is_dir(top, fs) do
    table.insert(missing, top)
    local parent = vim.fn.fnamemodify(top, ':h')
    if parent == top then break end
    top = parent
  end
  local ok, err = fs.mkdirp(dir, 493)
  if not M.is_dir(dir, fs) then return false, ok and 'not a directory' or tostring(err) end
  M.fsync_dir(top, fs)
  for i = #missing, 2, -1 do M.fsync_dir(missing[i], fs) end
  return true, nil
end

-- Write `str` to a new file at `path` (a temp name, which must not exist),
-- with `mode`, and fsync it
-- Returns: ok, err
local function write_new(path, str, mode, fs)
  local fd, err = fs.open(path, 'wx', mode or 420)
  if not fd then return false, err end
  local n, werr = fs.write(fd, str, 0)
  if n ~= #str then
    fs.close(fd)
    fs.unlink(path)
    return false, werr or string.format('short write (%d of %d bytes)', n or 0, #str)
  end
  local synced, serr = fs.fsync(fd)
  fs.close(fd)
  if not synced then
    fs.unlink(path)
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
function M.create(dir, n, events, mode, tmp_dir, fs)
  fs = fs or file.disk
  local parts = {}
  for i, ev in ipairs(events) do
    local ok, line = pcall(vim.json.encode, ev)
    if not ok then return nil, 'could not encode a ' .. tostring(ev.op) .. ' event' end
    parts[i] = line .. '\n'
  end
  if not M.ensure_dir(dir, fs) then return nil, 'Could not create ' .. dir end
  local tmp = tmp_dir and (tmp_dir .. '/' .. vim.fn.fnamemodify(dir, ':t') .. '.tmp.' .. state.pid())
    or (dir .. '.tmp.' .. state.pid())
  local res, err = M.create_file(M.path(dir, n), table.concat(parts), mode, tmp, fs)
  if res == 'created' then
    M.fsync_dir(vim.fn.fnamemodify(dir, ':h'), fs)
    if tmp_dir then M.fsync_dir(tmp_dir, fs) end
  end
  return res, err
end

-- Create `path` holding `str`, with `mode`, never replacing it: written to
-- `tmp` (default `<path>.tmp.<pid>`), fsync'ed, hard-linked to `path`
-- (which fails if it exists, as O_EXCL would, but never shows a partial
-- file), and `path`'s dir fsync'ed.
-- Returns: 'created', 'exists' (nothing written), or nil and an error
function M.create_file(path, str, mode, tmp, fs)
  fs = fs or file.disk
  tmp = tmp or (path .. '.tmp.' .. state.pid())
  fs.unlink(tmp)
  local ok, err = write_new(tmp, str, mode, fs)
  if not ok then return nil, 'Could not write ' .. tmp .. ': ' .. tostring(err) end
  local linked, lerr, lname = fs.link(tmp, path)
  fs.unlink(tmp)
  if not linked then
    if lname == 'EEXIST' then return 'exists' end
    return nil, 'Could not create ' .. path .. ': ' .. tostring(lerr)
  end
  M.fsync_dir(vim.fn.fnamemodify(path, ':h'), fs)
  return 'created'
end

-- The sha256 of `data` (hex), or nil if it can't be hashed
function M.sha(data)
  local ok, sha = pcall(vim.fn.sha256, data)
  if not ok or type(sha) ~= 'string' or #sha ~= 64 then return nil end
  return sha
end

return M
