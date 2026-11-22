-- Neovims killed on the simulated fs (test/sim_fs.lua): a production store
-- ended at the fs call it is parked on, as the kernel ends a killed
-- process, with no cleanup of its own.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated process kill tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local file = require('quickfix-review.file')
local segment = require('quickfix-review.store.segment')
local store = require('quickfix-review.store')

local LOC = sim_fs.LOC
local EVENTS = LOC.events
local PID_FILE = LOC.lock .. '/pid'
local LOCK_EX_NB = 6

-- The path a pending fs call is about: its own, or its fd's
local function path_of(S, call)
  if call.path then return call.path end
  local h = call.fd and S.handles[call.fd]
  return h and h.path
end

local function data_of(S, path)
  local ino = S.paths[path]
  return ino and S.files[ino].data
end

-- A time stamp, as one string to compare
local function ts(t) return string.format('%d.%09d', t.sec, t.nsec) end

---------------------------------------------------------------------------
-- The simulator's process death, by example

-- One store (pid 1001), the actor 'one', adding comments, killed at the
-- first fs call it parks at that at(call, S) accepts, `bytes` of a pending
-- write landing. setup(S) (optional) runs first.
-- Returns S, and the call it was killed at
local function kill_one(at, bytes, setup)
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim')
  if setup then setup(S) end
  local st = S.new_store(gen.rng(2), 1001)
  local killed
  S.on_step = function()
    local call = S.pending.one
    if not killed and call and at(call, S) then
      killed = call
      S.kill('one', bytes)
    end
  end
  local co = coroutine.create(function()
    for i = 1, 4 do store.add({ filename = abs, lnum = 1, kind = 'note', body = 'comment ' .. i }) end
  end)
  local notify = vim.notify
  vim.notify = function() end
  local ok, err = pcall(S.run, { { name = 'one', co = co, store = st } })
  vim.notify = notify
  if not ok then error(err, 0) end
  assert.truthy(killed, 'killed at the call')
  return S, killed
end

-- A setup recording the lock directory's mtime as its mkdir stamped it
local function mkdir_stamp(into)
  return function(S)
    local mkdir = S.fs.mkdir
    S.fs.mkdir = function(path, ...)
      local ok, err, code = mkdir(path, ...)
      if ok and path == LOC.lock then into.mtime = ts(S.dirs[path].mtime) end
      return ok, err, code
    end
  end
end

assert.run_test('sim kill: killed holding the flock and the mkdir lock, mid-append: the flock is free, the lock and a prefix stay, the pid is dead', function()
  local seg, before, held
  local S, call = kill_one(function(call, S)
    local path = path_of(S, call)
    if call.op ~= 'write' or not (path and path:match('/%d+%.jsonl$')) then return false end
    seg = S.handles[call.fd].ino
    before = S.files[seg].data
    local holder = S.locks[S.paths[LOC.flock]]
    held = holder ~= nil and S.handles[holder].owner == 'one'
    return true
  end, 7)
  assert.truthy(held, 'it held the flock')
  assert.equals(data_of(S, PID_FILE), '1001\n', 'the lock directory and its pid file stay')
  assert.equals(S.files[seg].data, before .. call.data:sub(1, 7), 'the segment holds the prefix that landed')
  for _, h in pairs(S.handles) do assert.not_equals(h.owner, 'one', 'none of its descriptions is open') end
  local fd = S.fs.open(LOC.flock, 'a', 420)
  assert.truthy(S.fs.flock(fd, LOCK_EX_NB), 'another description\'s LOCK_EX|LOCK_NB succeeds')
  local other = S.new_store(gen.rng(3), 1002)
  assert.falsy(other.services.pid_alive(1001), 'its pid reads dead')
  S.new_store(gen.rng(4), 1001)
  assert.truthy(other.services.pid_alive(1001), 'a later store given the pid is alive')
end)

assert.run_test('sim kill: killed between the lock\'s mkdir and its pid file\'s open: the directory\'s mtime is its mkdir\'s', function()
  local made = {}
  local S = kill_one(function(call) return call.op == 'open' and call.path == PID_FILE end, nil, mkdir_stamp(made))
  assert.truthy(S.dirs[LOC.lock], 'the lock directory stays')
  assert.falsy(S.paths[PID_FILE], 'the open is not done')
  assert.equals(ts(S.dirs[LOC.lock].mtime), made.mtime, 'its mtime is its mkdir\'s')
end)

assert.run_test('sim kill: killed after the pid file\'s open, before its write lands: no pid, and the directory\'s mtime is the open\'s', function()
  local made = {}
  local S = kill_one(function(call, S) return call.op == 'write' and path_of(S, call) == PID_FILE end, 0,
    mkdir_stamp(made))
  assert.equals(data_of(S, PID_FILE), '', 'an empty pid file')
  local opened = ts(S.files[S.paths[PID_FILE]].mtime)
  assert.equals(ts(S.dirs[LOC.lock].mtime), opened, 'the directory\'s mtime is the open\'s')
  assert.not_equals(opened, made.mtime, 'a later stamp than its mkdir\'s')
end)

assert.run_test('sim kill: killed between a segment\'s link and its temp\'s removal: a later removal of the temp changes the segment\'s ctime', function()
  local seg1, tmp = segment.path(EVENTS, 1), EVENTS .. '.tmp.1001'
  local S = kill_one(function(call, S)
    return call.op == 'unlink' and call.path == tmp and S.paths[tmp] ~= nil and S.paths[tmp] == S.paths[seg1]
  end)
  assert.truthy(S.paths[tmp], 'the temp name stays')
  local before = S.fs.stat(seg1)
  assert.truthy(S.fs.unlink(tmp), 'the temp removed later')
  local after = S.fs.stat(seg1)
  assert.not_equals(ts(after.ctime), ts(before.ctime), 'the segment\'s ctime moves')
  assert.equals(ts(after.mtime), ts(before.mtime), 'its mtime does not')
  assert.not_equals(file.id(after), file.id(before), 'its stat identity changes')
end)

assert.run_test('sim kill: killed at a link or a rename: it is not done', function()
  local seg1, tmp = segment.path(EVENTS, 1), EVENTS .. '.tmp.1001'
  local S = kill_one(function(call) return call.op == 'link' and call.to == seg1 end)
  assert.falsy(S.paths[seg1], 'the link is not done')
  assert.truthy(data_of(S, tmp):match('^[^\n]+\n$'), 'the temp holds its whole header')

  -- A break of the lock an earlier Neovim, now dead, left
  S = kill_one(function(call) return call.op == 'rename' and call.from == LOC.lock end, nil, function(S)
    S.mkdirs(LOC.lock)
    S.bind(PID_FILE, '999\n')
  end)
  assert.equals(data_of(S, PID_FILE), '999\n', 'the lock directory is not moved')
  for path in pairs(S.dirs) do assert.falsy(path:find('.stale-', 1, true), 'nothing moved aside: ' .. path) end
end)

test_helper.cleanup_test_environment()

return assert
