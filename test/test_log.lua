-- Tests for the event log file: tolerant reads and appends (the lock: test_lock.lua)
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning event log tests...')

test_helper.setup_test_environment()
local log = require('quickfix-review.log')

local HEADER = '{"op":"header","v":3,"journal_id":"00000000000000aa","seg":1}\n'

local function line(id)
  return vim.json.encode({ op = 'add', eid = 'e-' .. id, ts = 1,
    comment = { id = id, filename = '/f', lnum = 1, kind = 'note', body = id } }) .. '\n'
end

local function write_bytes(path, content, mode)
  local fh = io.open(path, mode or 'wb')
  assert.truthy(fh, 'can open ' .. path)
  fh:write(content)
  fh:close()
end

local function capture_notify(fn)
  local calls = {}
  local original = vim.notify
  vim.notify = function(msg, level) table.insert(calls, { msg = msg, level = level }) end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
  return calls
end

local function fresh()
  local path = vim.fn.tempname() .. '-log.jsonl'
  os.remove(path)
  return path
end

assert.run_test('a torn line in the middle is skipped with a warning naming its line', function()
  local path = fresh()
  write_bytes(path, HEADER .. line('a') .. '{"op":"add","comm\n' .. line('b'))
  local result
  local calls = capture_notify(function() result = log.read(path) end)
  assert.truthy(result, 'read succeeds')
  assert.equals(result.header.journal_id, '00000000000000aa', 'header read')
  assert.length(result.events, 2, 'both good events read')
  assert.equals(result.events[2].comment.id, 'b', 'the event after the torn line read')
  assert.length(calls, 1, 'one warning')
  assert.truthy(calls[1].msg:find('line 3 of ' .. path, 1, true), 'names the line: ' .. calls[1].msg)
  assert.equals(calls[1].level, vim.log.levels.WARN, 'as a warning')
  os.remove(path)
end)

assert.run_test('trailing bytes after the last newline are not consumed', function()
  local path = fresh()
  local head = HEADER .. line('a')
  local partial = line('b')
  write_bytes(path, head .. partial:sub(1, 20))
  local result
  local calls = capture_notify(function() result = log.read(path) end)
  assert.length(result.events, 1, 'only the complete event')
  assert.equals(result.offset, #head, 'offset stops before the partial line')
  assert.equals(result.lines, 2, 'two lines read')
  assert.length(calls, 0, 'no warning for an unfinished line')

  -- The writer finishes its line; reading on from the offset picks it up
  write_bytes(path, partial:sub(21), 'ab')
  local tail = log.read(path, result.offset, result.lines)
  assert.length(tail.events, 1, 'the finished event read')
  assert.equals(tail.events[1].comment.id, 'b', 'whole, not split')
  assert.equals(tail.offset, #head + #partial, 'offset at the end')
  assert.equals(tail.lines, 3, 'line count carried on')
  os.remove(path)
end)

assert.run_test('append after a torn tail starts a new line', function()
  local path = fresh()
  write_bytes(path, HEADER .. '{"op":"add","torn')
  assert.truthy(log.append(path, { log.event('add', { comment = { id = 'c', filename = '/f', lnum = 1 } }) }),
    'appended')
  local result
  local calls = capture_notify(function() result = log.read(path) end)
  assert.length(result.events, 1, 'the appended event decodes')
  assert.equals(result.events[1].comment.id, 'c', 'intact')
  assert.length(calls, 1, 'the torn line is its own unreadable line')
  assert.truthy(calls[1].msg:find('line 2 of', 1, true), 'line 2')
  os.remove(path)
end)

assert.run_test('events get distinct eids; append writes several in one go', function()
  local path = fresh()
  local header = log.segment_header(log.new_journal_id(), 1)
  assert.truthy(header.journal_id:match('^%x+$') and #header.journal_id == 16, '16 hex journal_id')
  assert.equals(header.v, 3, 'a v3 segment header')
  local a, b = log.event('add', {}), log.event('add', {})
  assert.not_equals(a.eid, b.eid, 'distinct eids')
  assert.equals(type(a.ts), 'number', 'ts set')
  assert.truthy(log.append(path, { header, a, b }, 384), 'appended')
  assert.equals(vim.fn.getfperm(path), 'rw-------', 'created with the mode given')
  local result = log.read(path)
  assert.equals(result.header.journal_id, header.journal_id, 'header first')
  assert.length(result.events, 2, 'both events')
  os.remove(path)
end)

assert.run_test('a file without a header is not a log; reading past its end fails', function()
  local path = fresh()
  write_bytes(path, line('a'))
  local result, err = log.read(path)
  assert.equals(result, nil, 'refused')
  assert.truthy(err:find('not a quickfix-review log', 1, true), 'says why: ' .. tostring(err))
  assert.truthy(err:find(path .. '.bad', 1, true), 'names the manual fix: ' .. err)
  write_bytes(path, HEADER)
  result, err = log.read(path, 1000)
  assert.equals(result, nil, 'shorter than the offset')
  assert.truthy(err:find('shorter', 1, true), 'says so')
  os.remove(path)
end)

-- Run `fn` with vim.uv[name] replaced by `wrap(original, ...)`, restoring it
-- whether or not `fn` throws: every test file shares this Neovim
local function with_uv(name, wrap, fn)
  local original = vim.uv[name]
  vim.uv[name] = function(...) return wrap(original, ...) end
  local ok, err = pcall(fn)
  vim.uv[name] = original
  if not ok then error(err, 0) end
end

-- An fs_read that returns half the bytes asked for the first time, then
-- `after(original, ...)` (default: the real read)
local function half_once(after)
  local calls = 0
  return function(original, fd, size, offset)
    calls = calls + 1
    if calls == 1 then return original(fd, math.floor(size / 2), offset) end
    if after then return after(original, fd, size, offset) end
    return original(fd, size, offset)
  end
end

local function failing_fstat() return nil, 'EIO: i/o error', 'EIO' end

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  assert.truthy(fh, 'can open ' .. path)
  local data = fh:read('*a')
  fh:close()
  return data
end

assert.run_test('parse matches read', function()
  local torn = line('b')
  local fixtures = {
    { name = 'a torn line in the middle', bytes = HEADER .. line('a') .. '{"op":"add","comm\n' .. line('b') },
    { name = 'trailing bytes', bytes = HEADER .. line('a') .. torn:sub(1, 20) },
    { name = 'read on from an offset', bytes = HEADER .. line('a') .. torn, from = #(HEADER .. line('a')), lines = 2 },
    { name = 'a torn tail, then an append', bytes = HEADER .. '{"op":"add","torn\n' .. line('c') },
    { name = 'a header and two events', bytes = HEADER .. line('a') .. line('b') },
    { name = 'no header', bytes = line('a') },
    { name = 'an empty file', bytes = '' },
    { name = 'no newline', bytes = HEADER:sub(1, 10) },
  }
  for _, fx in ipairs(fixtures) do
    local path = fresh()
    write_bytes(path, fx.bytes)
    local read, read_err, parsed, parse_err
    local read_calls = capture_notify(function() read, read_err = log.read(path, fx.from, fx.lines, {}) end)
    local parse_calls = capture_notify(function()
      parsed, parse_err = log.parse(read_bytes(path):sub((fx.from or 0) + 1), fx.from, fx.lines, {}, path)
    end)
    assert.truthy(vim.deep_equal(parse_calls, read_calls), fx.name .. ': the same warnings')
    assert.equals(parse_err, read_err, fx.name .. ': the same error')
    assert.equals(parsed == nil, read == nil, fx.name .. ': both succeed or both fail')
    if read then
      for _, key in ipairs({ 'events', 'offset', 'lines', 'header' }) do
        assert.truthy(vim.deep_equal(parsed[key], read[key]), fx.name .. ': the same ' .. key)
      end
      assert.truthy(vim.deep_equal(log.header_of(fx.bytes), log.read_header(path)), fx.name .. ': the same header_of')
    end
    os.remove(path)
  end
  -- The warning is made once per line number, through `seen`
  local seen = {}
  local bytes = HEADER .. '{"torn\n'
  local calls = capture_notify(function()
    log.parse(bytes, 0, 0, seen, 'here')
    log.parse(bytes, 0, 0, seen, 'here')
  end)
  assert.length(calls, 1, 'warned once')
  assert.truthy(calls[1].msg:find('line 2 of here', 1, true), 'names `where`: ' .. calls[1].msg)
end)

assert.run_test('a range is read whole', function()
  local file = require('quickfix-review.file')
  local path = fresh()
  write_bytes(path, '0123456789')
  local snap = file.read(path, 3, 7)
  assert.equals(snap.data, '3456', 'bytes 3..6')
  assert.equals(snap.from, 3, 'from kept')
  local stat = vim.uv.fs_stat(path)
  assert.equals(snap.stat.ino, stat.ino, "the file's inode")
  assert.equals(snap.id, file.id(stat), 'the id of the file')
  assert.equals(file.id(nil), nil, 'no id without a stat')

  assert.equals(file.read(path).data, '0123456789', 'the whole file by default')
  assert.equals(file.read(path, 8, 100).data, '89', 'upto clamped to the size')
  assert.equals(file.read(path, 10).data, '', 'an empty range at the end')
  local reads = 0
  with_uv('fs_read', function(original, ...)
    reads = reads + 1
    return original(...)
  end, function() snap = file.read(path, 4, 4) end)
  assert.equals(snap.data, '', 'an empty range')
  assert.equals(reads, 0, 'reads nothing')

  -- A change to the file changes its id
  write_bytes(path, 'x', 'ab')
  assert.not_equals(file.read(path).id, snap.id, 'the id follows the size')
  os.remove(path)
end)

assert.run_test('a short read is continued', function()
  local file = require('quickfix-review.file')
  local path = fresh()
  write_bytes(path, '0123456789')
  local snap, err
  with_uv('fs_read', half_once(), function() snap, err = file.read(path, 2, 10) end)
  assert.truthy(snap, 'read: ' .. tostring(err))
  assert.equals(snap.data, '23456789', 'the whole range')
  os.remove(path)
end)

assert.run_test('a read that cannot be whole is refused', function()
  local file = require('quickfix-review.file')
  local path = fresh()
  local snap, err, code = file.read(path)
  assert.equals(snap, nil, 'a missing file is refused')
  assert.equals(code, 'ENOENT', 'with the libuv error name')
  assert.truthy(err:find('Could not read ' .. path .. ': ', 1, true), 'says so: ' .. tostring(err))

  write_bytes(path, '0123456789')
  snap, err, code = file.read(path, 11)
  assert.equals(snap, nil, 'from past the end is refused')
  assert.equals(err, path .. ' is shorter than what was read of it', 'says so')
  assert.equals(code, 'ESHORT', 'with the code ESHORT')

  with_uv('fs_fstat', failing_fstat, function() snap, err = file.read(path) end)
  assert.equals(snap, nil, 'a failed stat is refused')
  assert.equals(err, 'Could not stat ' .. path, 'says so')

  with_uv('fs_read', half_once(function() return '' end), function() snap, err = file.read(path) end)
  assert.equals(snap, nil, 'a file that ends early is refused')
  assert.equals(err, 'Could not read ' .. path .. ': short read', 'says so')

  with_uv('fs_read', function() return nil, 'EIO: i/o error', 'EIO' end, function()
    snap, err, code = file.read(path)
  end)
  assert.equals(snap, nil, 'a failed read is refused')
  assert.equals(err, 'Could not read ' .. path .. ': EIO: i/o error', 'says so')
  assert.equals(code, 'EIO', 'with the libuv error name')
  os.remove(path)
end)

assert.run_test('a failed stat refuses the segment', function()
  local path = fresh()
  write_bytes(path, HEADER .. line('a'))
  local result, err
  with_uv('fs_fstat', failing_fstat, function() result, err = log.read(path) end)
  assert.equals(result, nil, 'refused, not read as empty')
  assert.equals(err, 'Could not stat ' .. path, 'says so')
  local header = true
  with_uv('fs_fstat', failing_fstat, function() header, err = log.read_header(path) end)
  assert.equals(header, nil, 'no header from a file that cannot be stat\'d')
  assert.equals(err, 'Could not stat ' .. path, 'with the stat\'s error')
  os.remove(path)
end)

assert.run_test('inspect refuses a segment it cannot read with the read\'s error, not as headerless', function()
  local journal = require('quickfix-review.store.journal')
  local dir = vim.fn.tempname() .. '-events'
  vim.fn.mkdir(dir, 'p')
  local path = dir .. '/000001.jsonl'
  write_bytes(path, HEADER .. line('a'))
  local info, err = journal.inspect(dir)
  assert.truthy(info, 'a readable segment: ' .. tostring(err))

  with_uv('fs_fstat', failing_fstat, function() info, err = journal.inspect(dir) end)
  assert.equals(info, nil, 'a failed stat is refused')
  assert.equals(err, 'Could not stat ' .. path, 'says the stat failed')

  with_uv('fs_read', function() return nil, 'EIO: i/o error', 'EIO' end, function()
    info, err = journal.inspect(dir)
  end)
  assert.equals(info, nil, 'a failed read is refused')
  assert.equals(err, 'Could not read ' .. path .. ': EIO: i/o error', 'says the read failed')

  write_bytes(path, line('a'))
  info, err = journal.inspect(dir)
  assert.equals(info, nil, 'a readable segment without a header is refused')
  assert.equals(err, path .. ' has no header line', 'says it has none')
  vim.fn.delete(dir, 'rf')
end)

assert.run_test('a short read loses nothing', function()
  local file = require('quickfix-review.file')
  local path = fresh()
  local bytes = HEADER .. line('a') .. line('b') .. line('c')
  write_bytes(path, bytes)
  local result, err
  with_uv('fs_read', half_once(), function() result, err = log.read(path) end)
  assert.truthy(result, 'read: ' .. tostring(err))
  assert.length(result.events, 3, 'every event')
  assert.equals(result.events[3].comment.id, 'c', 'the last one too')
  assert.equals(result.offset, #bytes, 'offset at the end')
  assert.equals(result.ino, vim.uv.fs_stat(path).ino, "the file's inode")

  local snap
  with_uv('fs_read', half_once(), function() snap = file.read(path) end)
  assert.equals(snap.data, bytes, 'file.read gives every byte')
  assert.equals(snap.stat.size, #bytes, 'with the stat')
  with_uv('fs_read', half_once(), function() snap = file.read(path, 0, #HEADER) end)
  assert.equals(snap.data, HEADER, 'and every byte of a prefix')
  assert.equals(file.read(path, 0, #bytes + 100).data, bytes, 'a file shorter than upto gives all it has')
  os.remove(path)
end)

test_helper.cleanup_test_environment()

return assert
