-- Neovims frozen, and the machine suspended, on the simulated fs
-- (test/sim_fs.lua): a production store stopped for a time with its pid
-- alive, its descriptions and its flocks held, as the kernel stops a
-- process; then the review the others open, and its lock, checked.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')
local check = dofile(test_helper.root .. '/test/sim_check.lua')

print('\nRunning simulated process freeze tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local journal = require('review.store.journal')
local lock = require('review.store.lock')
local store = require('review.store')

local LOC = sim_fs.LOC
local PID_FILE = LOC.lock .. '/pid'
local PROBE = sim_fs.ROOT .. '/probe'
local data_of = check.data_of
local TIMED_OUT_FLOCK = 'Timed out waiting for the lock ' .. LOC.flock

---------------------------------------------------------------------------
-- The simulator's freeze and suspend, by example

-- The simulation with its repo made
local function new_sim()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(sim_fs.ROOT)
  return S
end

-- Whether the pending call of the actor `name` is a stat of PROBE
local function at_probe(S, name)
  local call = S.pending[name]
  return call ~= nil and call.op == 'stat' and call.path == PROBE
end

assert.run_test('sim freeze: a store frozen holding both locks: another store\'s add times out on the flock, the lock and the pid stay, and it releases once thawed', function()
  local S = new_sim()
  local a, b = S.new_store(gen.rng(2), 1001), S.new_store(gen.rng(3), 1002)
  local FREEZE_MS = 3000
  local inside, froze_at, thawed_at, b_done_at = false, nil, nil, nil
  local seen = {}
  S.on_step = function()
    if not froze_at and inside and at_probe(S, 'A') then
      froze_at = S.now_ns
      S.freeze('A', FREEZE_MS, 'before')
    end
  end
  local actors = {
    { name = 'A', store = a, co = coroutine.create(function()
      journal.locked(LOC, function()
        inside = true
        S.fs.stat(PROBE)
        thawed_at = S.now_ns
      end, S.fs)
    end) },
    { name = 'B', store = b, co = coroutine.create(function()
      while not froze_at do coroutine.yield() end
      seen.ok, seen.err = store.add({ filename = abs, lnum = 1, kind = 'note', body = 'during the freeze' })
      b_done_at = S.now_ns
      seen.pid = data_of(S, PID_FILE)
      seen.lock_dir = S.dirs[LOC.lock] ~= nil
      seen.alive = S.alive[1001]
      local holder = S.locks[S.paths[LOC.flock]]
      seen.held_by = holder and S.handles[holder].owner
    end) },
  }
  local notify = vim.notify
  vim.notify = function() end
  local ok, err = pcall(S.run, actors)
  vim.notify = notify
  if not ok then error(err, 0) end
  assert.falsy(seen.ok, 'the add failed')
  assert.truthy(tostring(seen.err):find(TIMED_OUT_FLOCK, 1, true), 'with the flock timeout: ' .. tostring(seen.err))
  assert.truthy(b_done_at < froze_at + FREEZE_MS * 1e6, 'it gave up during the freeze')
  assert.equals(seen.pid, '1001\n', 'the frozen store\'s pid file stays')
  assert.truthy(seen.lock_dir, 'its lock directory stays')
  assert.truthy(seen.alive, 'its pid stays alive')
  assert.equals(seen.held_by, 'A', 'it still holds the flock')
  assert.truthy(thawed_at, 'its pending call happened once thawed')
  assert.truthy(thawed_at >= froze_at + FREEZE_MS * 1e6, 'not before the thaw time')
  assert.falsy(S.dirs[LOC.lock], 'it released the mkdir lock')
  assert.equals(S.locks[S.paths[LOC.flock]], nil, 'and the flock')
end)

assert.run_test('sim freeze: a store frozen 2 s right after its flock returned EWOULDBLOCK, the holder releasing meanwhile: it times out with the lock free', function()
  local S = new_sim()
  local holder, taker = S.new_store(gen.rng(2), 1002), S.new_store(gen.rng(3), 1001)
  local FREEZE_MS = 2000
  local held, released, froze_at, r, t0 = false, false, nil, nil, nil
  S.on_step = function()
    local call = S.pending.T
    local ino = S.paths[LOC.flock]
    local who = ino and S.locks[ino]
    if not froze_at and call and call.op == 'flock' and who and S.handles[who].owner == 'H' then
      froze_at = S.now_ns
      S.freeze('T', FREEZE_MS, 'after')
    end
    -- Once T has stopped holding the answer EWOULDBLOCK, H lets go
    if froze_at and not released and S.actors.T.thaw and S.actors.T.thaw > S.now_ns then released = true end
  end
  local actors = {
    { name = 'H', store = holder, co = coroutine.create(function()
      journal.locked(LOC, function()
        held = true
        while not released do coroutine.yield() end
      end, S.fs)
    end) },
    { name = 'T', store = taker, co = coroutine.create(function()
      while not held do coroutine.yield() end
      t0 = S.now_ns
      r = vim.F.pack_len(lock.with_lock(LOC, function() return true end, taker, S.fs))
    end) },
  }
  local ok, err = pcall(S.run, actors)
  if not ok then error(err, 0) end
  assert.truthy(froze_at, 'it was frozen at its flock')
  assert.truthy(S.flock_failed.T, 'its flock failed')
  assert.falsy(r[1], 'the taker did not take the lock')
  assert.equals(r[2], TIMED_OUT_FLOCK, 'it timed out')
  assert.truthy(S.now_ns - t0 >= FREEZE_MS * 1e6, 'after the freeze')
  assert.equals(S.locks[S.paths[LOC.flock]], nil, 'the flock is free')
  assert.falsy(S.dirs[LOC.lock], 'and so is the mkdir lock')
end)

assert.run_test('sim suspend: 60 s moves the wall clock, not the monotonic clock nor a frozen actor\'s thaw time', function()
  local S = new_sim()
  local st = S.new_store(gen.rng(2), 1001)
  local before, after, called_at
  S.on_step = function()
    if before then return end
    S.freeze('X', 5000, 'before')
    before = { time = st.services.time(), now = S.now_ns, hr = st.services.hrtime(), thaw = S.actors.X.thaw }
    S.suspend(60000)
    after = { time = st.services.time(), now = S.now_ns, hr = st.services.hrtime(), thaw = S.actors.X.thaw }
  end
  S.run({ { name = 'X', store = st, co = coroutine.create(function()
    S.fs.stat(PROBE)
    called_at = S.now_ns
  end) } })
  assert.equals(after.time - before.time, 60, 'time() moves 60 s')
  assert.equals(after.now, before.now, 'the monotonic clock does not')
  assert.equals(after.hr, before.hr, 'nor hrtime')
  assert.equals(after.thaw, before.thaw, 'nor the thaw time')
  assert.truthy(called_at >= before.thaw, 'the actor stayed frozen through the suspend')
  assert.truthy(called_at - before.now < 6e9, 'and woke at its thaw time, not 60 s on')
end)

assert.run_test('sim freeze: a frozen actor under S.only counts as asleep: the clock jumps to its thaw time and S.only stays', function()
  local S = new_sim()
  local st = S.new_store(gen.rng(2), 1001)
  local only_after, at
  S.on_step = function()
    if at then return end
    S.only = 'X'
    S.freeze('X', 2000, 'before')
    at = S.now_ns
  end
  S.run({ { name = 'X', store = st, co = coroutine.create(function()
    S.fs.stat(PROBE)
    only_after = S.only
    at = S.now_ns - at
  end) } })
  assert.equals(only_after, 'X', 'S.only stays')
  assert.truthy(at >= 2e9 and at < 2.1e9, 'the clock jumped to the thaw time: ' .. at)
end)

assert.run_test('sim freeze: each call happens whole: a write of a store frozen before it lands entirely once thawed, one frozen after it already has', function()
  for _, when in ipairs({ 'before', 'after' }) do
    local S = new_sim()
    local st = S.new_store(gen.rng(2), 1001)
    local path = sim_fs.ROOT .. '/f'
    S.bind(path, '')
    local seen
    S.on_step = function()
      local call = S.pending.X
      if not seen and call and call.op == 'write' then
        seen = { calls = true }
        S.freeze('X', 1000, when)
      end
    end
    S.run({ { name = 'X', store = st, co = coroutine.create(function()
      local fd = S.fs.open(path, 'a', 420)
      S.fs.write(fd, 'hello world\n')
      seen.after_call = data_of(S, path)
      S.fs.close(fd)
    end) } })
    assert.equals(data_of(S, path), 'hello world\n', when .. ': the whole write landed')
    assert.equals(seen.after_call, 'hello world\n', when .. ': the caller sees it done')
  end
end)

test_helper.cleanup_test_environment()

return assert
