-- The append-only event segments that hold a review (docs/journal.md): one
-- JSON object per line, each line ending in \n. A segment's first line is a
-- header; every other line is an event (see reduce.lua for what each op
-- means). Events carry `eid` (a per-process nonce, "-", a counter) and `ts`
-- (unix ms, informational only): the order of events is the order of the
-- lines, segment after segment.
--
-- Header: {"op":"header","v":3,"journal_id":"<16 hex>","seg":N}
--
-- Nothing in a segment is ever rewritten, so no change can lose data.
-- Readers are tolerant: a line that fails to decode is skipped (with a
-- warning), and bytes after the last \n (another process's write in flight)
-- are left for a later read.
local M = {}

local file = require('review.file')

local uv = vim.uv or vim.loop

-- The log format: numbered segments with a journal_id (docs/journal.md).
-- A segment whose header has a higher v is refused (never shown empty, nor
-- appended to).
M.VERSION = 3

local function hex(bytes)
  return (bytes:gsub('.', function(b) return string.format('%02x', b:byte()) end))
end

-- Per store (store/state.lua): nonce, per-process, so two Neovims never
-- mint the same eid; counter, the events made
local state = require('review.store.state')
local st = state.slot('log', function()
  return { nonce = hex(state.random(4)), counter = 0 }
end)

local function now_ms()
  local sec, usec = state.gettimeofday()
  return sec * 1000 + math.floor(usec / 1000)
end

-- A new event: `fields` with op, eid and ts added
function M.event(op, fields)
  local s = st()
  s.counter = s.counter + 1
  local ev = fields or {}
  ev.op = op
  ev.eid = s.nonce .. '-' .. s.counter
  ev.ts = now_ms()
  return ev
end

-- A new journal's id
function M.new_journal_id()
  return hex(state.random(8))
end

-- The header of segment `seg` of the journal `journal_id`
function M.segment_header(journal_id, seg)
  return { op = 'header', v = M.VERSION, journal_id = journal_id, seg = seg }
end

local function is_header(ev)
  return type(ev) == 'table' and ev.op == 'header' and type(ev.journal_id) == 'string' and ev.journal_id ~= ''
end

-- A header written by a newer version of the plugin, in a format this one
-- may not understand
local function too_new(ev)
  return type(ev.v) == 'number' and ev.v > M.VERSION
end
M.too_new = too_new

-- Append `events` to the log at `path` (created with `mode` if missing) in a
-- single write(2), so a record is never split and records of two processes
-- never interleave; then fsync. Not io.open: stdio buffering splits a long
-- line into several writes. If the log does not end in \n (an earlier short
-- write, or a torn record), a \n is written first, so the torn record stays
-- one undecodable line instead of swallowing this one. The fd is not kept.
-- Call with the log's lock held. Every file operation goes through `fs`
-- (default file.disk).
-- Returns: ok (boolean), err (string or nil), landed: how many of `events`
-- are in the log as complete lines (#events on success; on a failed write,
-- fsync or close, the ones written whole, which a read will see; nil when
-- nothing was written)
function M.append(path, events, mode, fs)
  fs = fs or file.disk
  local parts = {}
  for i, ev in ipairs(events) do
    local ok, line = pcall(vim.json.encode, ev)
    if not ok then return false, 'could not encode a ' .. tostring(ev.op) .. ' event' end
    parts[i] = line .. '\n'
  end
  local data = table.concat(parts)

  local fd, err = fs.open(path, 'a+', mode or 420)
  if not fd then return false, err end
  local function fail(e, landed)
    fs.close(fd)
    return false, e or 'unknown error', landed
  end

  local stat, serr = fs.fstat(fd)
  if not stat then return fail(serr) end
  local prefix = 0
  if stat.size > 0 then
    local last, rerr = fs.read(fd, 1, stat.size - 1)
    if not last then return fail(rerr) end
    if last ~= '\n' then data, prefix = '\n' .. data, 1 end
  end

  local n, werr = fs.write(fd, data)
  if not n then return fail(werr) end
  if n ~= #data then
    -- The events whose \n was written landed whole
    local _, landed = data:sub(prefix + 1, n):gsub('\n', '')
    return fail(string.format('short write (%d of %d bytes)', n, #data), landed)
  end
  local synced, ferr = fs.fsync(fd)
  if not synced then return fail(ferr, #events) end
  local closed, cerr = fs.close(fd)
  if not closed then return false, cerr, #events end
  return true, nil, #events
end

-- The complete lines of `data`, the bytes of a log from byte `from` (default
-- 0, the start of a line; `lines` is how many lines precede it, for
-- messages), with no IO. `where` names the log in messages (its path). Every
-- line that fails to decode is skipped with a warning naming its line number.
-- Bytes after the last \n are not consumed. From 0, the first line must be a
-- header. `seen`, a table the caller keeps, makes the warning once per line
-- number: lines warned about are recorded in it.
-- Returns: { events, offset, lines, header (from 0 only) }, or nil and an
-- error when the first line is not a header this version reads
function M.parse(data, from, lines, seen, where)
  from, lines = from or 0, lines or 0
  local result = { events = {}, offset = from, lines = lines }
  local pos = 1
  while true do
    local nl = data:find('\n', pos, true)
    if not nl then break end
    local line = data:sub(pos, nl - 1)
    pos = nl + 1
    result.lines = result.lines + 1
    local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if not ok or type(ev) ~= 'table' or type(ev.op) ~= 'string' then ev = nil end

    if from == 0 and result.lines == 1 then
      if not is_header(ev) then
        return nil, where .. ' is not a review log (its first line is not a header, possibly torn by an'
          .. ' interrupted write); to rebuild it, move it aside (e.g. rename it to ' .. where .. '.bad) and restart'
          .. ' Neovim'
      end
      if too_new(ev) then
        return nil, string.format('%s was written by a newer version of review.nvim (format v%s, this'
          .. ' version reads up to v%d); upgrade the plugin to read or change it', where, tostring(ev.v), M.VERSION)
      end
      result.header = ev
    elseif ev then
      table.insert(result.events, ev)
    elseif line ~= '' and not (seen and seen[result.lines]) then
      if seen then seen[result.lines] = true end
      vim.notify(string.format('review: skipping unreadable line %d of %s', result.lines, where),
        vim.log.levels.WARN)
    end
  end
  result.offset = from + pos - 1
  return result
end

-- The header that `data` (a log's first bytes) starts with: a complete first
-- line that is a header, of any version; or nil
function M.header_of(data)
  local line = data:match('^([^\n]*)\n')
  if not line then return nil end
  local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  return ok and is_header(ev) and ev or nil
end

-- Read the complete lines of the log at `path` from byte `from` (default 0,
-- the start of a line; `lines` is how many lines precede it, for messages):
-- one snapshot read (file.read, through `fs`, default file.disk) of the rest
-- of the file, then M.parse.
-- Returns: { events, offset, lines, header (from 0 only), ino (of the file
-- read) }, or nil and an error when the file can't be read whole or stat'd,
-- is shorter than `from`, or has no header
function M.read(path, from, lines, seen, fs)
  from = from or 0
  local snap, err = file.read(path, from, nil, fs)
  if not snap then return nil, err end
  local result, perr = M.parse(snap.data, from, lines, seen, path)
  if not result then return nil, perr end
  result.ino = snap.stat.ino
  return result
end

-- The header of the log or segment at `path` (a complete first line, within
-- its first 4096 bytes, that is a header, of any version), or nil when it has
-- none. A file that can't be read is not one without a header: nil, the
-- read's error and its libuv error name (file.read, through `fs`)
function M.read_header(path, fs)
  local snap, err, code = file.read(path, 0, 4096, fs)
  if not snap then return nil, err, code end
  return M.header_of(snap.data)
end

-- Whether `data` (a log's bytes) starts with a header this version reads
function M.readable_header(data)
  local line = data:match('^([^\n]*)\n')
  if not line then return false end
  local ok, ev = pcall(vim.json.decode, line)
  return ok and is_header(ev) and not too_new(ev)
end

-- Whether process `pid` may be alive: only a definite ESRCH says it is not
-- (the mkdir lock's staleness check, and the removal of a dead mkdir lock
-- under the flock, store/lock.lua)
function M.pid_alive(pid)
  local alive, _, name = uv.kill(pid, 0)
  return alive or name ~= 'ESRCH'
end

return M
