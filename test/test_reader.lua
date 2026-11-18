-- Tests for the journal's reader (lua/quickfix-review/store/reader.lua): a
-- cursor over the segments that checks each file against what it read of it
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning journal reader tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file([[
line 1
line 2
line 3
]])
local abs = vim.fn.fnamemodify(test_file, ':p')
local storage_file = test_helper.storage_file
local events = test_helper.events_path()
local uv = vim.uv or vim.loop

-- Simulate quitting (with no checkpoint) and reopening Neovim
local function restart()
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  qf = require('quickfix-review')
  qf.setup({ storage_file = storage_file })
  return require('quickfix-review.store')
end

-- A fresh instance with no review on disk
local function fresh_review()
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  return restart()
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

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local data = fh:read('*a')
  fh:close()
  return data
end

local function write_bytes(path, bytes)
  local fh = io.open(path, 'wb')
  assert.truthy(fh, 'opened ' .. path)
  fh:write(bytes)
  fh:close()
end

-- Rename a file holding `bytes` over `path` (a git checkout)
local function replace(path, bytes)
  local tmp = path .. '.tmp.test'
  write_bytes(tmp, bytes)
  assert.truthy(uv.fs_rename(tmp, path), 'renamed over ' .. path)
end

-- An add event's line, as another Neovim writes it
local function add_line(id, body)
  return vim.json.encode({ op = 'add', eid = 'e-' .. id, ts = 1700000000000,
    comment = { id = id, filename = 'a.lua', kind = 'note', body = body or id, lnum = 1, end_lnum = 1 } }) .. '\n'
end

local function ids_of(list)
  local out = {}
  for i, c in ipairs(list) do out[i] = c.id end
  return table.concat(out, ',')
end

local function sync_data() return require('quickfix-review.store.sync').sync_data() end

assert.run_test('reader.new refuses a position whose tail could not be read', function()
  local reader = require('quickfix-review.store.reader')
  local fields = { events = events, journal_id = 'j', seg = 1, path = test_helper.segment_path(1), ino = 1,
    offset = 10, lines = 1, sealed = {} }
  local R, why = reader.new(fields)
  assert.equals(R, nil, 'no reader')
  assert.equals(why, 'stale', 'stale')
  R = reader.new(vim.tbl_extend('force', fields, { offset = 0 }))
  assert.truthy(R, 'at the start of the file nothing was read before the position')
  assert.equals(R.tail, '', 'its tail is empty')
  R = reader.new(vim.tbl_extend('force', fields, { tail = 'x' }))
  assert.truthy(R, 'a tail read gives a reader')
  assert.equals(R.offset, 10, 'at the position given')
end)

assert.run_test('a load whose tail cannot be read fails with changed while it was read, the review unchanged', function()
  local store = fresh_review()
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added')
  local journal = require('quickfix-review.store.journal')
  local before, comments = journal.position(), ids_of(journal.comments())
  assert.equals(before.mode, 'v3', 'loaded')
  local seg1 = test_helper.segment_path(1)
  -- Replaced: the next sync loads the review again
  replace(seg1, read_bytes(seg1) .. add_line('other'))
  -- The replay reads fine; the tail read after it does not
  local original_replay, original_open = journal.replay, uv.fs_open
  journal.replay = function(...)
    local r, err = original_replay(...)
    if r then
      local path = r.path
      uv.fs_open = function(p, ...)
        if p == path then
          uv.fs_open = original_open
          return nil, 'EIO: i/o error', 'EIO'
        end
        return original_open(p, ...)
      end
    end
    return r, err
  end
  local ok, err
  local calls = capture_notify(function() ok, err = sync_data() end)
  journal.replay, uv.fs_open = original_replay, original_open
  assert.falsy(ok, 'the sync fails')
  assert.equals(err, events .. ' changed while it was read', 'says why')
  local shown = false
  for _, c in ipairs(calls) do
    if tostring(c.msg):find(events .. ' changed while it was read; the review will not be modified', 1, true) then
      shown = true
    end
  end
  assert.truthy(shown, 'the refusal is shown: ' .. vim.inspect(calls))
  assert.equals(vim.inspect(journal.position()), vim.inspect(before), 'the position is unchanged')
  assert.equals(ids_of(journal.comments()), comments, 'the comments in memory are unchanged')
  -- Nothing failing, the next sync loads it
  assert.truthy(sync_data(), 'the next sync reads')
  assert.equals(ids_of(journal.comments()), comments .. ',other', 'and loads the review again')
end)

test_helper.remove_storage()
restart()
test_helper.cleanup_test_environment()

return assert
