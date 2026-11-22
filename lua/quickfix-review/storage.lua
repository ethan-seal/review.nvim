-- Storage functionality for quickfix-review.nvim
local M = {}

local segment = require('quickfix-review.store.segment')

local uv = vim.uv or vim.loop

-- Replace `path` with `str` so that readers only ever see the old or the new
-- contents: write a per-process temp file next to it, fsync, then rename it
-- over `path` and fsync its directory, so the rename survives a crash.
-- On failure the temp file is removed and `path` is untouched.
-- A symlink is followed, so the link stays and its target is replaced, and an
-- existing file keeps its permission bits. With `tmp_dir` (an in-repo
-- review's local/tmp, see location.ensure_tmp) the temp file is written
-- there instead, and that dir is fsync'ed too.
-- Returns: ok (boolean), err (string or nil)
function M.atomic_write(path, str, tmp_dir)
  -- A new file (or a dangling link) has no realpath: write `path` itself
  local target = uv.fs_realpath(path) or path
  local stat = uv.fs_stat(target)
  local mode = stat and bit.band(stat.mode, 511) or 420 -- 0777 mask; new files 0644
  local tmp = segment.tmp_for(target, tmp_dir)
  local fd, err = uv.fs_open(tmp, 'w', mode)
  if not fd then return false, err end

  local function fail(e)
    if fd then uv.fs_close(fd) end
    uv.fs_unlink(tmp)
    return false, e or 'unknown error'
  end

  -- fs_open's mode is narrowed by the umask; an existing file's mode is not
  if stat then
    local chmoded, merr = uv.fs_fchmod(fd, mode)
    if not chmoded then return fail(merr) end
  end

  local n, werr = uv.fs_write(fd, str, 0)
  if not n then return fail(werr) end
  if n ~= #str then return fail(string.format('short write (%d of %d bytes)', n, #str)) end

  local synced, serr = uv.fs_fsync(fd)
  if not synced then return fail(serr) end

  local closed, cerr = uv.fs_close(fd)
  fd = nil
  if not closed then return fail(cerr) end

  local renamed, rerr = uv.fs_rename(tmp, target)
  if not renamed then return fail(rerr) end
  segment.fsync_dir(vim.fn.fnamemodify(target, ':h'))
  if tmp_dir then segment.fsync_dir(tmp_dir) end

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
