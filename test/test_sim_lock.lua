-- The simulated fs's locks (test/sim_fs.lua) against the disk: seeded
-- sequences of flock calls on up to three open file descriptions of one
-- file, and of the mkdir lock's calls on a lock dir holding a pid file and on
-- the private folder it is published from (renamed onto the lock dir, which
-- may be missing, empty, hold a pid file or be a plain file), run through
-- file.disk in this process and on the simulated fs, give the same
-- result and errno at every step
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated lock tests...')

test_helper.setup_test_environment()

local file = require('review.file')
-- Declares flock for LuaJIT's FFI, which file.disk.flock calls
require('review.store.lock')

local LOCK_EX_NB, LOCK_UN = 6, 8
local SLOTS, LENGTH = 3, 40

-- The steps of `seed`, in the paths under `base`: { what, describe, slot }
-- or { what, path(s) }. Slots are only flock'ed or closed while open, as
-- lock.lua does.
local function steps(seed, base)
  local rng = gen.rng(seed * 7 + 3)
  local F, L, A = base .. '/journal.lock', base .. '/lock', base .. '/lock.aside'
  local P = base .. '/lock.0a1b2c3d.tmp.1001'
  local open, out = {}, {}
  local dir_steps = {
    { what = 'mkdir', path = L }, { what = 'rmdir', path = L }, { what = 'rmdir', path = A },
    { what = 'pid', path = L .. '/pid' }, { what = 'unlink', path = L .. '/pid' },
    { what = 'unlink', path = A .. '/pid' }, { what = 'rename', path = L, to = A },
    { what = 'rename', path = A, to = L },
    { what = 'mkdir', path = P }, { what = 'pid', path = P .. '/pid' }, { what = 'pid', path = P .. '/pid' },
    { what = 'rename', path = P, to = L }, { what = 'rename', path = P, to = L },
    { what = 'file', path = L }, { what = 'stat', path = L .. '/pid' }, { what = 'stat', path = L .. '/pid' },
    { what = 'unlink', path = P .. '/pid' }, { what = 'rmdir', path = P },
  }
  for _ = 1, LENGTH do
    local step
    if rng:int(1, 2) == 1 then
      local k = rng:int(1, SLOTS)
      if not open[k] then
        step = { what = 'open', slot = k, path = F }
        open[k] = true
      else
        step = { what = rng:pick({ 'lock', 'lock', 'unlock', 'close' }), slot = k }
        if step.what == 'close' then open[k] = nil end
      end
    else
      step = rng:pick(dir_steps)
    end
    table.insert(out, step)
  end
  for k in pairs(open) do table.insert(out, { what = 'close', slot = k }) end
  return out
end

local function describe(step, base)
  local function rel(p) return p and p:sub(#base + 2) end
  if step.slot then return string.format('%s description %d', step.what, step.slot) end
  return step.what .. ' ' .. rel(step.path) .. (step.to and (' ' .. rel(step.to)) or '')
end

-- Run `list` through `fs`; the result of each step as one string
local function run(fs, list)
  local fds, out = {}, {}
  local function uv_result(ok, _, code) return ok and 'ok' or tostring(code) end
  for i, step in ipairs(list) do
    local r
    if step.what == 'open' then
      local fd, _, code = fs.open(step.path, 'a', 420)
      fds[step.slot] = fd
      r = fd and 'ok' or tostring(code)
    elseif step.what == 'close' then
      r = uv_result(fs.close(fds[step.slot]))
      fds[step.slot] = nil
    elseif step.what == 'lock' or step.what == 'unlock' then
      local ok, errno = fs.flock(fds[step.slot], step.what == 'lock' and LOCK_EX_NB or LOCK_UN)
      r = tostring(ok) .. (ok and '' or (' errno ' .. tostring(errno)))
    elseif step.what == 'file' then
      local fd, _, code = fs.open(step.path, 'w', 420)
      if fd then fs.close(fd) end
      r = fd and 'ok' or tostring(code)
    elseif step.what == 'stat' then
      r = uv_result(fs.stat(step.path))
    elseif step.what == 'pid' then
      local fd, _, code = fs.open(step.path, 'w', 420)
      if fd then
        local n = fs.write(fd, '123\n', 0)
        fs.close(fd)
        r = 'wrote ' .. tostring(n)
      else
        r = tostring(code)
      end
    elseif step.what == 'mkdir' then
      r = uv_result(fs.mkdir(step.path, 448))
    elseif step.what == 'rmdir' then
      r = uv_result(fs.rmdir(step.path))
    elseif step.what == 'unlink' then
      r = uv_result(fs.unlink(step.path))
    elseif step.what == 'rename' then
      -- What the folder renamed onto holds, as the fs under test sees it
      local onto = ''
      if step.to:match('/lock$') then
        local names = fs.stat(step.to) and fs.list(step.to)
        onto = ' onto ' .. (names and (#names == 0 and 'an empty folder' or 'a folder with a file') or 'nothing')
      end
      r = uv_result(fs.rename(step.path, step.to)) .. onto
    end
    out[i] = r
  end
  for _, fd in pairs(fds) do fs.close(fd) end
  return out
end

-- The disk's and the simulation's results of `seed`, and its steps
local function compare(seed)
  local base = vim.fn.tempname() .. '-simlock'
  vim.fn.mkdir(base, 'p')
  local list = steps(seed, base)
  local ok, disk = pcall(run, file.disk, list)
  vim.fn.delete(base, 'rf')
  if not ok then error(disk, 0) end
  local S = sim_fs.new(gen.rng(seed))
  S.mkdirs(base)
  local sim = run(S.fs, list)
  return disk, sim, list, base
end

local function listing(seed)
  local disk, sim, list, base = compare(seed)
  local lines = {}
  for i, step in ipairs(list) do
    lines[i] = string.format('  %d. %s: disk %s, sim %s', i, describe(step, base), disk[i], sim[i])
  end
  return table.concat(lines, '\n')
end

assert.run_test('property: sim lock: flock, mkdir, rmdir and rename (a private folder published onto the lock dir) give the disk\'s results', function()
  local contended, busy, planted, below = 0, 0, 0, 0
  local published = {}
  gen.check('sim lock', function(seed)
    local disk, sim, list, base = compare(seed)
    for i, step in ipairs(list) do
      if disk[i] ~= sim[i] then
        error(string.format('step %d (%s): disk %s, sim %s', i, describe(step, base), disk[i], sim[i]), 0)
      end
      if step.what == 'lock' and disk[i] ~= 'true' then contended = contended + 1 end
      if step.what == 'mkdir' and disk[i] == 'EEXIST' then busy = busy + 1 end
      if step.what == 'file' and disk[i] == 'ok' then planted = planted + 1 end
      if step.what == 'stat' and disk[i] == 'ENOTDIR' then below = below + 1 end
      if step.what == 'rename' and step.to:match('/lock$') and step.path:match('%.tmp%.') then
        published[disk[i]] = true
      end
    end
  end, { listing = listing })
  assert.truthy(contended > 0, 'some flock was contended')
  assert.truthy(busy > 0, 'some mkdir found the lock dir')
  assert.truthy(planted > 0, 'some plain file was made at the lock path')
  assert.truthy(below > 0, 'some stat of the pid path below a plain file gave ENOTDIR')
  for _, case in ipairs({ 'ok onto nothing', 'ok onto an empty folder', 'ENOTEMPTY onto a folder with a file' }) do
    assert.truthy(published[case], 'some private folder was renamed: ' .. case .. ' (' .. vim.inspect(published) .. ')')
  end
end)

-- The scheduler's clock (test/sim_fs.lua S.run): waits are timers on one
-- clock, and idle time is skipped
local WAIT_NS = 10 * 1e6

local function clock_sim()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim')
  return S
end

assert.run_test('sim clock: two stores both waiting 10 ms with nothing else runnable move the clock 10 ms, not 20', function()
  local S = clock_sim()
  local woke = {}
  local function actor(k)
    local wait = S.new_store(gen.rng(k), 2000 + k).services.wait
    return { name = 'w' .. k, co = coroutine.create(function() wait(10); woke[k] = S.now_ns end) }
  end
  local t0 = S.now_ns
  S.run({ actor(1), actor(2) })
  assert.equals(t0 + WAIT_NS, S.now_ns, 'the clock moved by one wait')
  assert.equals(t0 + WAIT_NS, woke[1], 'the first woke at its wake time')
  assert.equals(t0 + WAIT_NS, woke[2], 'the second woke at its wake time')
end)

assert.run_test('sim clock: a store asleep while another works wakes only once the clock reaches its wake time', function()
  local S = clock_sim()
  local wait = S.new_store(gen.rng(1), 2001).services.wait
  local waited_at, slept_until, worked_until
  local sleeper = coroutine.create(function()
    waited_at = S.now_ns
    wait(10)
    slept_until = S.now_ns
  end)
  local worker = coroutine.create(function()
    for i = 1, 50 do S.fs.mkdir('/sim/d' .. i) end
    worked_until = S.now_ns
  end)
  S.run({ { name = 'sleeper', co = sleeper }, { name = 'worker', co = worker } })
  assert.truthy(worked_until < waited_at + WAIT_NS, 'the worker finished before the wake time')
  assert.equals(waited_at + WAIT_NS, slept_until, 'the sleeper woke at its wake time, not before')
end)

assert.run_test('sim clock: an actor in S.spin() while the only other is asleep: the clock jumps and the run ends', function()
  local S = clock_sim()
  local wait = S.new_store(gen.rng(1), 2001).services.wait
  local flag = false
  local t0 = S.now_ns
  local sleeper = coroutine.create(function()
    wait(10)
    flag = true
  end)
  local spinner = coroutine.create(function()
    while not flag do S.spin() end
  end)
  S.run({ { name = 'sleeper', co = sleeper }, { name = 'spinner', co = spinner } })
  assert.truthy(flag, 'the sleeper woke')
  assert.equals(t0 + WAIT_NS, S.now_ns, 'the clock jumped to the wake time')
end)

assert.run_test('sim clock: an S.only actor asleep: the clock jumps to its wake time, no other actor resumed, S.only stays', function()
  local S = clock_sim()
  local wait = S.new_store(gen.rng(1), 2001).services.wait
  local t0, only_after, other_ran, other_at = S.now_ns, nil, 0, nil
  S.only = 'solo'
  local solo = coroutine.create(function()
    wait(10)
    only_after = S.only
    other_at = other_ran
  end)
  local other = coroutine.create(function()
    for _ = 1, 5 do
      other_ran = other_ran + 1
      coroutine.yield()
    end
  end)
  S.run({ { name = 'solo', co = solo }, { name = 'other', co = other } })
  assert.equals('solo', only_after, 'S.only stayed while the actor slept')
  assert.equals(0, other_at, 'no other actor ran meanwhile')
  assert.equals(5, other_ran, 'the other ran once S.only was cleared')
  assert.equals(t0 + WAIT_NS, S.now_ns, 'the clock jumped to the wake time')
end)

-- The wall clock (test/sim_fs.lua S.step): it steps, the monotonic clock
-- does not
assert.run_test('sim clock: a step moves time and gettimeofday by it, and not hrtime', function()
  local S = clock_sim()
  local sv = S.new_store(gen.rng(1), 2001).services
  local h0, t0 = sv.hrtime(), sv.time()
  local s0, us0 = sv.gettimeofday()
  S.step(10000)
  local s1, us1 = sv.gettimeofday()
  assert.equals(h0, sv.hrtime(), 'hrtime stays')
  assert.equals(t0 + 10, sv.time(), 'time moves forward by it')
  assert.equals(s0 + 10, s1, 'gettimeofday\'s seconds move by it')
  assert.equals(us0, us1, 'its microseconds stay')
  S.step(-2500)
  assert.equals(h0, sv.hrtime(), 'hrtime stays')
  assert.equals(t0 + 7, sv.time(), 'time moves back by it')
  local s2, us2 = sv.gettimeofday()
  assert.equals((s1 * 1e6 + us1) - 2500000, s2 * 1e6 + us2, 'gettimeofday moves back by it')
  assert.equals(S.wall(), sv.time(), 'time is the one reader\'s seconds')
  assert.equals('clock step -2500.000 ms', S.trace[#S.trace], 'the step is in the trace')
end)

assert.run_test('sim clock: three steps back over one microsecond: every later stamp differs from every earlier one', function()
  local S = clock_sim()
  local seen, n = {}, 0
  local function stamp(t)
    local key = string.format('%d.%09d', t.sec, t.nsec)
    assert.falsy(seen[key], 'stamp ' .. key .. ' given twice')
    seen[key] = true
    n = n + 1
  end
  for _ = 1, 3 do stamp(S.tick()) end
  for i = 1, 3 do
    S.step(-0.001)
    stamp(S.tick())
    stamp(S.tick())
    stamp(S.mkdirs('/sim/d' .. i) or S.dirs['/sim/d' .. i].mtime)
    stamp(S.bind('/sim/f' .. i, '').mtime)
  end
  S.step(-3600000)
  for _ = 1, 5 do stamp(S.tick()) end
  assert.equals(n, 3 + 3 * 4 + 5, 'every stamp was checked')
end)

test_helper.cleanup_test_environment()

return assert
