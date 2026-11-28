-- The power cut on the simulated fs (test/sim_fs.lua): what a power cut
-- leaves of the files, by example.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated power loss tests...')

test_helper.setup_test_environment()

local LOCK_EX_NB = 6
local SEEDS = 60

local function data_of(S, path)
  local ino = S.paths[path]
  return ino and S.files[ino].data
end

-- A wall clock reading as one number of nanoseconds
local function wall_ns(S)
  local sec, nsec = S.wall()
  return sec * 1e9 + nsec
end

-- Run `body(S)` on a fresh simulation of each of SEEDS seeds, with /sim made
-- before the run, then cut the power; `check(S, seed)` reads what is left.
-- Returns the set of outcomes `check` returned
local function over_seeds(body, check)
  local seen = {}
  for seed = 1, SEEDS do
    local S = sim_fs.new(gen.rng(seed))
    S.mkdirs('/sim')
    body(S)
    S.power_loss()
    local outcome = check(S, seed)
    if outcome ~= nil then seen[outcome] = true end
  end
  return seen
end

local function sync_dir(S, path)
  local fd = S.fs.open(path, 'r', 0)
  S.fs.fsync(fd)
  S.fs.close(fd)
end

assert.run_test('sim power: writes since a file\'s fsync: its fsynced bytes plus a seeded prefix of them; fsynced: all of them', function()
  local function writes(fsync_after)
    return function(S)
      S.bind('/sim/f', 'X')
      local fd = S.fs.open('/sim/f', 'a', 420)
      for i, piece in ipairs({ 'a', 'b', 'c' }) do
        S.fs.write(fd, piece)
        if i == fsync_after then S.fs.fsync(fd) end
      end
    end
  end
  local function data(S) return data_of(S, '/sim/f') end

  local seen = over_seeds(writes(nil), data)
  for _, want in ipairs({ 'X', 'Xa', 'Xab', 'Xabc' }) do assert.truthy(seen[want], 'some seed keeps ' .. want) end
  assert.equals(vim.tbl_count(seen), 4, 'and nothing else: ' .. vim.inspect(seen))

  seen = over_seeds(writes(1), data)
  for want in pairs(seen) do assert.truthy(vim.tbl_contains({ 'Xa', 'Xab', 'Xabc' }, want), 'kept ' .. want) end
  assert.truthy(seen.Xa and seen.Xabc, 'the fsynced byte, or all of them')

  seen = over_seeds(writes(3), data)
  assert.equals(vim.inspect(seen), vim.inspect({ Xabc = true }), 'every byte fsynced: all of them')
end)

assert.run_test('sim power: a truncation since the fsync may be lost, the fsynced bytes then stay', function()
  local seen = over_seeds(function(S)
    S.bind('/sim/f', 'old')
    local fd = S.fs.open('/sim/f', 'w', 420)
    S.fs.write(fd, 'new')
  end, function(S) return data_of(S, '/sim/f') end)
  for _, want in ipairs({ 'old', '', 'new' }) do assert.truthy(seen[want], 'some seed keeps ' .. vim.inspect(want)) end
  assert.equals(vim.tbl_count(seen), 3, 'and nothing else: ' .. vim.inspect(seen))
end)

assert.run_test('sim power: a new file\'s entry in a directory never fsynced: kept or lost; fsynced: kept, its bytes as fsynced', function()
  local function make(fsync_file, fsync_dir)
    return function(S)
      local fd = S.fs.open('/sim/new', 'w', 420)
      S.fs.write(fd, 'data')
      if fsync_file then S.fs.fsync(fd) end
      S.fs.close(fd)
      if fsync_dir then sync_dir(S, '/sim') end
    end
  end
  local function data(S) return tostring(data_of(S, '/sim/new')) end

  local seen = over_seeds(make(true, false), data)
  assert.equals(vim.inspect(seen), vim.inspect({ ['nil'] = true, data = true }), 'its file fsynced, never its directory')

  seen = over_seeds(make(true, true), data)
  assert.equals(vim.inspect(seen), vim.inspect({ data = true }), 'its file and its directory fsynced')

  -- The entry is kept, the bytes are not: a prefix of the one write
  seen = over_seeds(make(false, true), data)
  assert.equals(vim.inspect(seen), vim.inspect({ [''] = true, data = true }), 'its directory fsynced, never its file')
end)

assert.run_test('sim power: a hard link keeps what its inode\'s fsync promised, and its name once its directory is fsynced', function()
  local function link(fsync_dir)
    return function(S)
      local fd = S.fs.open('/sim/tmp', 'wx', 420)
      S.fs.write(fd, 'data', 0)
      S.fs.fsync(fd)
      S.fs.close(fd)
      assert.truthy(S.fs.link('/sim/tmp', '/sim/name'), 'linked')
      if fsync_dir then sync_dir(S, '/sim') end
      S.fs.unlink('/sim/tmp')
    end
  end
  local function state(S)
    -- Whichever name stays holds the fsynced bytes
    for _, p in ipairs({ '/sim/tmp', '/sim/name' }) do
      if S.paths[p] then assert.equals(data_of(S, p), 'data', p .. ' holds the fsynced bytes') end
    end
    return (S.paths['/sim/tmp'] and 'tmp ' or '') .. (S.paths['/sim/name'] and 'name' or '')
  end

  local seen = over_seeds(link(false), state)
  assert.truthy(seen[''] and seen['name'], 'its name may be lost, or kept: ' .. vim.inspect(seen))
  assert.truthy(seen['tmp name'], 'both names may stay')

  seen = over_seeds(link(true), function(S)
    state(S)
    assert.truthy(S.paths['/sim/name'], 'its name, its directory fsynced after the link, stays')
    return state(S)
  end)
  assert.truthy(seen['name'] and seen['tmp name'], 'the unlink of the temp, made later, may be lost: ' .. vim.inspect(seen))
end)

assert.run_test('sim power: a rename is kept or lost whole; a directory never fsynced into its parent may vanish with all under it', function()
  local seen = over_seeds(function(S)
    S.bind('/sim/a', 'x')
    S.fs.rename('/sim/a', '/sim/b')
  end, function(S)
    assert.equals(S.paths['/sim/a'] ~= nil, S.paths['/sim/b'] == nil, 'the file is at one name only')
    return S.paths['/sim/a'] and 'a' or 'b'
  end)
  assert.truthy(seen.a and seen.b, 'the rename may be lost, or kept: ' .. vim.inspect(seen))

  seen = over_seeds(function(S)
    S.fs.mkdir('/sim/d')
    local fd = S.fs.open('/sim/d/f', 'w', 420)
    S.fs.write(fd, 'x')
    S.fs.fsync(fd)
    S.fs.close(fd)
    sync_dir(S, '/sim/d')
  end, function(S)
    local dir, file = S.dirs['/sim/d'] ~= nil, S.paths['/sim/d/f'] ~= nil
    assert.equals(dir, file, 'the file is there when its directory is, and not otherwise')
    return dir
  end)
  assert.truthy(seen[true] and seen[false], 'the directory, never fsynced into /sim, may vanish with its file')

  -- State made before the run stays, in directories never fsynced
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim/p/q')
  S.bind('/sim/p/q/f', 'kept')
  S.power_loss()
  assert.equals(data_of(S, '/sim/p/q/f'), 'kept', 'setup state is durable')
end)

assert.run_test('sim power: a directory removed since its parent\'s fsync may come back, with its inode and times', function()
  local before
  local seen = over_seeds(function(S)
    S.mkdirs('/sim/d')
    sync_dir(S, '/sim')
    before = vim.deepcopy(S.dirs['/sim/d'])
    assert.truthy(S.fs.rmdir('/sim/d'), 'removed')
  end, function(S)
    local d = S.dirs['/sim/d']
    if d then assert.equals(vim.inspect(d), vim.inspect(before), 'it comes back as it was') end
    return d and 'kept' or 'gone'
  end)
  assert.equals(vim.inspect(seen), vim.inspect({ kept = true, gone = true }), 'the rmdir may be lost or kept')

  -- A lock's release: mkdir, pid written, pid unlinked, rmdir, none fsynced
  seen = over_seeds(function(S)
    S.fs.mkdir('/sim/l', 448)
    local fd = S.fs.open('/sim/l/pid', 'w', 420)
    S.fs.write(fd, '1001\n', 0)
    S.fs.close(fd)
    S.fs.unlink('/sim/l/pid')
    S.fs.rmdir('/sim/l')
  end, function(S)
    if not S.dirs['/sim/l'] then return 'released' end
    return S.paths['/sim/l/pid'] and 'left with its pid' or 'left empty'
  end)
  assert.truthy(seen.released and seen['left with its pid'] and seen['left empty'],
    'a cut after the release may leave the lock: ' .. vim.inspect(seen))
end)

assert.run_test('sim power: a directory descriptor keeps its inode: an fsync after the directory was renamed flushes its entries', function()
  local seen = over_seeds(function(S)
    S.mkdirs('/sim/p/d')
    S.fs.open('/sim/p/d/f', 'w', 420)
    local dfd = S.fs.open('/sim/p/d', 'r', 0)
    assert.truthy(S.fs.rename('/sim/p/d', '/sim/p/e'), 'renamed')
    S.fs.fsync(dfd)
  end, function(S)
    local at_d, at_e = S.paths['/sim/p/d/f'] ~= nil, S.paths['/sim/p/e/f'] ~= nil
    assert.truthy(at_d ~= at_e, 'the entry the fsync flushed is in the directory, under its old name or its new')
    return at_d and 'd' or 'e'
  end)
  assert.truthy(seen.d and seen.e, 'the rename, never fsynced, may be lost or kept: ' .. vim.inspect(seen))
end)

assert.run_test('sim power: after the cut no flock is held, every pid is dead, the monotonic clock restarts and the wall clock goes on', function()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim')
  local st = S.new_store(gen.rng(2), 1001)
  local held_before, wall_before
  S.on_step = function()
    local call = S.pending.one
    if call and call.op == 'stat' and not S.on_step_done then
      S.on_step_done = true
      held_before = next(S.locks) ~= nil
      wall_before = wall_ns(S)
      S.power_loss(2000)
    end
  end
  local co = coroutine.create(function()
    local fd = S.fs.open('/sim/lock', 'a', 420)
    S.fs.flock(fd, LOCK_EX_NB)
    S.fs.stat('/sim')
    error('the actor ran past the cut')
  end)
  S.run({ { name = 'one', co = co, store = st } })
  S.on_step = nil

  assert.truthy(held_before, 'the actor held the flock')
  assert.truthy(vim.tbl_contains(S.trace, 'kill one at stat sim: not done; fds closed: 3; pid 1001 dead'), 'it ended as a kill ends it')
  assert.equals(next(S.handles), nil, 'no description')
  assert.equals(next(S.locks), nil, 'no flock')
  local fd = S.fs.open('/sim/lock', 'a', 420)
  assert.truthy(S.fs.flock(fd, LOCK_EX_NB), 'another description\'s LOCK_EX|LOCK_NB succeeds')
  assert.equals(next(S.alive), nil, 'the process table is empty')
  assert.falsy(st.services.pid_alive(1001), 'its pid is dead')
  assert.equals(S.now_ns, 0, 'the monotonic clock restarts at 0')
  assert.equals(st.services.hrtime(), 0, 'hrtime reads it')
  assert.truthy(st.services.time() > math.floor(wall_before / 1e9), 'time() is past the cut')
  assert.truthy(wall_ns(S) > wall_before, 'the wall clock goes on')
end)

assert.run_test('sim power: a pending write lands a prefix before the cut, and the cut keeps a seeded prefix of what landed', function()
  local seen = {}
  for seed = 1, SEEDS do
    local S = sim_fs.new(gen.rng(seed))
    S.mkdirs('/sim')
    S.bind('/sim/f', '')
    local st = S.new_store(gen.rng(2), 1001)
    S.on_step = function()
      local call = S.pending.one
      if call and call.op == 'write' and not S.on_step_done then
        S.on_step_done = true
        S.power_loss()
      end
    end
    S.run({ { name = 'one', store = st, co = coroutine.create(function()
      local fd = S.fs.open('/sim/f', 'a', 420)
      S.fs.write(fd, 'abcdef')
    end) } })
    local got = data_of(S, '/sim/f')
    assert.truthy(('abcdef'):sub(1, #got) == got, 'a prefix of the write: ' .. got)
    seen[#got] = true
  end
  assert.truthy(seen[0] and seen[6], 'none of it, or all of it, for some seed')
end)

assert.run_test('sim power: the same seed cuts the same way', function()
  local function run(seed)
    local S = sim_fs.new(gen.rng(seed))
    S.mkdirs('/sim')
    for i = 1, 5 do
      local fd = S.fs.open('/sim/f' .. i, 'a', 420)
      S.fs.write(fd, 'x' .. i)
      S.fs.write(fd, 'y' .. i)
    end
    S.power_loss()
    return table.concat(S.trace, '\n')
  end
  for seed = 1, 5 do assert.equals(run(seed), run(seed), 'seed ' .. seed) end
end)

test_helper.cleanup_test_environment()

return assert
