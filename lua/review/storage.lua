-- Storage functionality for review.nvim
local M = {}

local file = require('review.file')
local segment = require('review.store.segment')

-- Replace `path` with `str` so that readers only ever see the old or the new
-- contents: write a per-process temp file next to it, fsync, then rename it
-- over `path` and fsync its directory, so the rename survives a crash.
-- On failure the temp file is removed and `path` is untouched.
-- A symlink is followed, so the link stays and its target is replaced, and an
-- existing file keeps its permission bits. With `tmp_dir` (an in-repo
-- review's local/tmp, see location.ensure_tmp) the temp file is written
-- there instead, and that dir is fsync'ed too. Every file operation goes
-- through `fs` (default file.disk, never the store's: export writes the
-- user's own file with this).
-- Returns: ok (boolean), err (string or nil)
function M.atomic_write(path, str, tmp_dir, fs)
  fs = fs or file.disk
  -- A new file (or a dangling link) has no realpath: write `path` itself
  local target = fs.realpath(path) or path
  local stat = fs.stat(target)
  local mode = stat and bit.band(stat.mode, 511) or 420 -- 0777 mask; new files 0644
  local tmp = segment.tmp_for(target, tmp_dir)
  local fd, err = fs.open(tmp, 'w', mode)
  if not fd then return false, err end

  local function fail(e)
    if fd then fs.close(fd) end
    fs.unlink(tmp)
    return false, e or 'unknown error'
  end

  -- open's mode is narrowed by the umask; an existing file's mode is not
  if stat then
    local chmoded, merr = fs.fchmod(fd, mode)
    if not chmoded then return fail(merr) end
  end

  local n, werr = fs.write(fd, str, 0)
  if not n then return fail(werr) end
  if n ~= #str then return fail(string.format('short write (%d of %d bytes)', n, #str)) end

  local synced, serr = fs.fsync(fd)
  if not synced then return fail(serr) end

  local closed, cerr = fs.close(fd)
  fd = nil
  if not closed then return fail(cerr) end

  local renamed, rerr = fs.rename(tmp, target)
  if not renamed then return fail(rerr) end
  segment.fsync_dir(vim.fn.fnamemodify(target, ':h'), fs)
  if tmp_dir then segment.fsync_dir(tmp_dir, fs) end

  return true, nil
end

-- Parse a v1-style comment text: "[ISSUE:L1-5] body | Response: reply". The
-- range is dropped (lnum/end_lnum are authoritative). Used for a legacy
-- `text` field in a record (see record.normalize).
-- Returns: kind (lowercase, or nil without a leading [KIND] prefix), body,
-- response (or nil)
function M.parse_text(text)
  local kind, rest = text:match('^%[([^:%]]+)[^%]]*%]%s*(.*)$')
  if not kind then rest = text end
  local body, response = rest:match('^(.-)%s*|%s*Response:%s*(.+)$')
  if not body then body = rest end
  return kind and kind:lower() or nil, body, response
end

-- A record as written: its `extra` fields flattened back to the top level,
-- where known fields win a clash. The in-memory record is not changed. This
-- is also the payload format of the event log (see log.lua).
local function serialise(c)
  if c.extra == nil then return c end
  local out = {}
  for k, v in pairs(c) do
    if k ~= 'extra' then out[k] = v end
  end
  for k, v in pairs(c.extra) do
    if out[k] == nil then out[k] = v end
  end
  return out
end

M.serialise = serialise

return M
