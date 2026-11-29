-- The power cut on the simulated fs (test/sim_fs.lua): what a power cut
-- leaves of the files, by example, then the review the plugin leaves,
-- checked over seeded runs.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')
local check = dofile(test_helper.root .. '/test/sim_check.lua')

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

---------------------------------------------------------------------------
-- The property: the review after a power loss

local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local config = require('review.config')
local journal = require('review.store.journal')
local lock = require('review.store.lock')
local log = require('review.log')
local store = require('review.store')
local sync = require('review.store.sync')

local LOC = sim_fs.LOC
local EVENTS = LOC.events
local PID_FILE = LOC.lock .. '/pid'
-- The pid file of the folder beside the lock (`<lock>.<8 hex>.tmp.<pid>`) a
-- taker publishes its lock from
local function private_pid_path(path)
  return path ~= nil
    and path:match('^' .. vim.pesc(LOC.lock) .. '%.%x%x%x%x%x%x%x%x%.tmp%.%d+/pid$') ~= nil
end
local function private_path(path)
  return path ~= nil and path:match('^' .. vim.pesc(LOC.lock) .. '%.%x%x%x%x%x%x%x%x%.tmp%.%d+$') ~= nil
end
local STEPS, MAX_BYTES = 10, 700
-- The two stores' pids: one's pid file torn after "100" names two
local PIDS = { one = 1001, two = 100 }
local C_PID = 1003
-- Where the power is cut: at the first moment an actor is parked at a call
-- of that kind (see kinds_of), once the actors have parked at `after`
-- calls; 'any': at any call
local TARGETS = { 'append', 'append', 'append_done', 'linked', 'mkdir', 'mkdir', 'dirsync', 'locked', 'pid_write',
  'pid_open', 'snap_write', 'snap_renamed', 'any', 'any' }
-- What the default seeds must cover: cuts in each kind, the lock each
-- attempt after the reboot meets, a cut that loses entries, one that loses
-- bytes, one that takes the whole review, and a live store the lock names
local COVERAGE = { 'append', 'append_done', 'linked', 'mkdir', 'dirsync', 'locked', 'pid_write', 'pid_open',
  'snap_write', 'snap_renamed',
  'free', 'no_pid', 'own_pid', 'live_pid', 'dead_pid', 'lost_entries', 'lost_bytes', 'review_gone',
  'step_in_attempt', 'blocker_takes', 'blocker_exits' }

-- The kinds of the pending fs call `call` of the actor `name`: append (a
-- write to a segment), append_done (closing a segment inside log.append,
-- after its fsync), linked (removing the temp of a segment already linked
-- to its name: between the link and its directory's fsync), mkdir (making
-- a directory but a lock's private folder), dirsync (an fsync of a directory), locked
-- (in the locked function: both locks held), pid_open (opening the pid
-- file of the lock's private folder: between its mkdir and the pid write),
-- snap_write (a
-- write to the temp of a snapshot), snap_renamed (a snapshot renamed to its
-- name, its folder not yet fsync'ed), pid_write
local function kinds_of(S, ctx, name, call)
  local k = {}
  if not call then return k end
  local h = call.fd and S.handles[call.fd]
  local path = call.path or (h and h.path)
  local tmp = LOC.tmp .. '/events.tmp.' .. PIDS[name]
  local segment_path = path and path:match('^' .. vim.pesc(EVENTS) .. '/%d+%.jsonl$')
  if call.op == 'write' then
    if private_pid_path(path) then k.pid_write = true end
    if segment_path then k.append = true end
  end
  if call.op == 'open' and private_pid_path(path) and call.flags == 'w' then k.pid_open = true end
  if call.op == 'close' and segment_path and ctx.appending[name] then k.append_done = true end
  check.snapshot_kinds(ctx, name, PIDS[name], call, path, k)
  if call.op == 'unlink' and path == tmp and S.paths[tmp] then
    for p, ino in pairs(S.paths) do
      if p ~= tmp and ino == S.paths[tmp] then k.linked = true end
    end
  end
  if call.op == 'mkdir' and not private_path(path) then k.mkdir = true end
  if call.op == 'fsync' and h and h.dir then k.dirsync = true end
  if ctx.in_fn[name] then k.locked = true end
  return k
end

-- One run of `seed`: two stores take seeded adds and syncs on a review the
-- first add creates (segments sealed at MAX_BYTES), and the power is cut at
-- a seeded point (or once they are done). After the reboot store C, in some
-- runs on the pid the lock names, and in some beside a live store D given
-- it, adds until it has taken the lock; then the review is checked.
-- Returns { trace, err, covered (the COVERAGE keys the run covered) }
local function run(seed)
  local plan = gen.rng(seed * 23 + 2)
  local S = sim_fs.new(gen.rng(seed * 23 + 1))
  local clock = gen.rng(seed * 23 + 12)
  local res = { trace = S.trace, covered = {} }
  local target = plan:pick(TARGETS)
  local after = plan:int(0, 150)
  local boot_ms = plan:pick({ 1, 1, 3000, 12000, 60000 })
  local c_mode = plan:pick({ 'fresh', 'own', 'live', 'live' })
  table.insert(S.trace, string.format('plan: cut at %s after %d calls; C on %s', target, after, c_mode))
  S.mkdirs(sim_fs.ROOT)
  -- The snapshot cache sizes and the steps that load snapshots in a live
  -- store come from a generator of their own, never a store's rng (its bytes
  -- are the store's entropy)
  local cache = gen.rng(seed * 23 + 14)
  local function cache_size() return cache:pick(check.CACHE_SIZES) end
  local stores = {}
  stores.one = S.new_store(gen.rng(seed * 23 + 3), PIDS.one, nil, cache_size())
  stores.two = S.new_store(gen.rng(seed * 23 + 4), PIDS.two, nil, cache_size())
  -- by_pid: the store names by pid; inside: the actors in lock.with_lock;
  -- in_fn: in its locked function; appending: the actors in log.append;
  -- acked: the bodies of the adds that returned success; lock_done: an
  -- attempt alone after the reboot succeeded
  local ctx = { by_pid = {}, inside = {}, in_fn = {}, appending = {}, acked = {}, snap_rng = gen.rng(seed * 23 + 13),
    cut = false, lock_done = false }
  local untrack = check.track_snapshot_writes(S, ctx)

  local function add(name, body) check.add(S, ctx, abs, name, body) end
  local function steps(name, my)
    for i = 1, STEPS do
      if cache:int(1, 4) == 1 then check.check_gets(S, ctx, name, stores[name]) end
      if my:int(1, 3) == 1 then
        table.insert(S.trace, name .. ' sync')
        store.all()
      else
        add(name, string.format('%s %d %s', name, i, my:hex(my:int(8, 40))))
      end
    end
  end
  -- Run fn as the store `name` (st), the only actor. Returns what fn returns.
  local function alone(name, st, fn)
    local out
    S.run({ { name = name, store = st, co = coroutine.create(function() out = fn() end) } })
    return out
  end

  -- Instruments: the lock attempts and the locked functions, the appends
  local orig = { with_lock = lock.with_lock, append = log.append }
  -- A lock attempt of C alone after the reboot is checked against today's
  -- behaviour (check.check_attempt)
  lock.with_lock = function(loc, fn, st, fs)
    local me = S.actor
    if not me or ctx.inside[me] then return orig.with_lock(loc, fn, st, fs) end
    local checked = ctx.cut and me == 'C' and not ctx.lock_done
    local before, t0, ages, stop
    if checked then
      S.only = me
      before, t0 = check.lock_state(S, st), S.now_ns
      if before.kind == 'no pid' then
        ages, stop = check.watch_ages(S, before, res.covered)
        -- In one attempt in two a step lands inside it
        if clock:int(1, 2) == 1 then
          local ms = clock:int(1, 4) == 1 and -3600000 or clock:pick({ -1, 1 }) * clock:int(1, 30000)
          S.step_in(clock:int(1, 80), ms)
        end
      end
    end
    ctx.inside[me] = true
    local r = vim.F.pack_len(pcall(orig.with_lock, loc, function()
      ctx.in_fn[me] = true
      local fr = vim.F.pack_len(pcall(fn))
      ctx.in_fn[me] = nil
      if not fr[1] then error(fr[2], 0) end
      return unpack(fr, 2, fr.n)
    end, st, fs))
    ctx.inside[me] = nil
    if checked then
      if stop then stop() end
      S.only = nil
      if r[1] then res.covered[(before.kind:gsub(' ', '_'))] = true end
      check.check_attempt(S, ctx, 'after the reboot', me, before, t0, r, ages)
    end
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end
  log.append = function(path, events, ...)
    local me = S.actor
    if me then ctx.appending[me] = true end
    local r = vim.F.pack_len(orig.append(path, events, ...))
    if me then ctx.appending[me] = nil end
    return unpack(r, 1, r.n)
  end

  -- The cut: at the first moment an actor is parked at a call of the target
  -- kind once the actors have parked at `after` calls, or once both are done
  S.on_step = function()
    if ctx.cut then return end
    local calls, done, hit = 0, true, false
    local kinds = {}
    for _, name in ipairs({ 'one', 'two' }) do
      local a = S.actors[name]
      if a then
        calls = calls + (S.calls[name] or 0)
        if coroutine.status(a.co) ~= 'dead' then
          done = false
          local k = kinds_of(S, ctx, name, S.pending[name])
          kinds[name] = k
          if target == 'any' or k[target] then hit = true end
        end
      end
    end
    if not done and not (calls >= after and hit) then return end
    for _, k in pairs(kinds) do
      for kind in pairs(k) do res.covered[kind] = true end
    end
    local report = S.power_loss(boot_ms)
    ctx.cut = true
    for _, d in ipairs(report.dirs) do
      if d.kept < d.of then res.covered.lost_entries = true end
    end
    for _, f in ipairs(report.files) do
      if f.kept < f.of then res.covered.lost_bytes = true end
    end
    if not S.dirs[EVENTS] then res.covered.review_gone = true end
  end

  local saved_max, notify = config.options.segment_max_bytes, vim.notify
  config.options.segment_max_bytes = MAX_BYTES
  -- Timed-out adds and torn lines are notified: not this test's output
  vim.notify = function() end
  local ok, err = pcall(function()
    S.run({
      { name = 'one', store = stores.one, co = coroutine.create(function() steps('one', gen.rng(seed * 23 + 6)) end) },
      { name = 'two', store = stores.two, co = coroutine.create(function() steps('two', gen.rng(seed * 23 + 7)) end) },
    })
    S.on_step = nil
    if not ctx.cut then error('the power was never cut', 0) end

    -- After the reboot: C (on the pid the lock names, or not) adds until a
    -- lock attempt alone has succeeded; a live store D the lock names takes
    -- the lock, or exits, once a timed-out attempt has met it
    local lock_pid = tonumber((data_of(S, PID_FILE) or ''):match('^%d+'))
    local c_pid = (c_mode == 'own' and lock_pid) or C_PID
    stores.C = S.new_store(gen.rng(seed * 23 + 9), c_pid, nil, cache_size())
    alone('C', stores.C, function() check.check_gets(S, ctx, 'C', stores.C) end)
    ctx.by_pid[c_pid] = 'C'
    if c_mode == 'live' and lock_pid then
      stores.D = S.new_store(gen.rng(seed * 23 + 5), lock_pid, nil, cache_size())
      ctx.by_pid[lock_pid] = 'D'
    end
    local cr = gen.rng(seed * 23 + 10)
    alone('C', stores.C, store.all)
    ctx.blocker = nil
    local adds, tries = cr:int(1, 4), 0
    while adds > 0 or not ctx.lock_done do
      tries = tries + 1
      if tries > 30 then error('C never took the lock', 0) end
      local b = ctx.blocker
      ctx.blocker = nil
      if b and cr:int(1, 2) == 1 then
        S.alive[lock_pid] = nil
        table.insert(S.trace, b .. ' exits')
        res.covered.blocker_exits = true
      elseif b then
        alone(b, stores[b], function() add(b, b .. ' takes ' .. cr:hex(8)) end)
        res.covered.blocker_takes = true
      end
      alone('C', stores.C, function() add('C', string.format('C %d %s', tries, cr:hex(cr:int(8, 40)))) end)
      adds = adds - 1
    end

    -- The review: the oracle's comments of the surviving segments, holding
    -- every add that returned success, are C's after a sync
    local want_list = check.check_acked(S, ctx)
    local want = vim.inspect(want_list)
    local got = alone('C', stores.C, function()
      sync.sync_data()
      return vim.inspect(journal.comments())
    end)
    if got ~= want then error('C holds ' .. got .. '\nthe files hold ' .. want, 0) end
  end)
  lock.with_lock, log.append = orig.with_lock, orig.append
  untrack()
  config.options.segment_max_bytes = saved_max
  vim.notify = notify
  S.on_step, S.only = nil, nil
  if not ok then res.err = err end
  return res
end

local function listing(trace)
  local lines = {}
  for i, t in ipairs(trace) do lines[i] = string.format('  %d. %s', i, t) end
  return table.concat(lines, '\n')
end

-- Property. After the power is cut at any fs call of a seeded run, and the
-- machine reboots, the review the plugin opens holds what the surviving
-- files hold (gen.oracle, never the production reducer), including every
-- add that returned success before the cut; and the first lock attempt made
-- alone after the reboot behaves as today's lock does (check_attempt). The
-- disk keeps what a POSIX disk may (test/sim_fs.lua S.power_loss: only
-- fsynced changes for certain).
assert.run_test('property: power loss: after the power is cut at any step, the review holds every acknowledged add, and the lock is taken back', function()
  local traces, seen = {}, {}
  gen.check('power loss', function(seed)
    local res = run(seed)
    traces[seed] = res.trace
    if res.err then error(res.err, 0) end
    for k in pairs(res.covered) do seen[k] = (seen[k] or 0) + 1 end
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
  if (vim.env.QFR_SEED or '') == '' then
    for _, k in ipairs(COVERAGE) do
      assert.truthy((seen[k] or 0) > 0, 'some run covered ' .. k .. ': ' .. vim.inspect(seen))
    end
  end
end)

assert.run_test('power loss: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed).trace), listing(run(seed).trace), 'seed ' .. seed)
  end
end)

assert.run_test('power loss: a failure gives its seed, the steps that ran with the power cut among them, and the assertion', function()
  local saved = vim.env.QFR_SEED
  vim.env.QFR_SEED = nil
  local trace
  local ok, err = pcall(gen.check, 'power loss', function(seed)
    trace = run(seed).trace
    if seed == 4 then error('forced on four', 0) end
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = 'power loss: failed on seed 4 (QFR_SEED=4 replays it)\n'
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(run(4).trace), 1, true), 'lists the steps that ran')
  assert.truthy(err:find('%d+%. power loss: the power is cut'), 'the power cut among them')
  assert.equals(err:sub(-#'forced on four'), 'forced on four', 'ends with the assertion')
end)

---------------------------------------------------------------------------
-- A snapshot already on disk, put by an add: flushed before its sha returns

local snapshots = require('review.snapshots')
local context = require('review.context')

local SNAP_LINES = { 'line 1', 'line 2', 'line 3' }
local SNAP_CONTENT = table.concat(SNAP_LINES, '\n') .. '\n'
local SNAP_SHA = vim.fn.sha256(SNAP_CONTENT)

-- Add a comment whose anchor names the snapshot of `lines` (put first, as
-- an add does). Returns: whether the add succeeded
local function add_naming(lines, body)
  local sha = snapshots.put(lines)
  if not sha then return false end
  return store.add({
    filename = abs, lnum = 1, kind = 'note', body = body,
    anchor = context.anchor(1, 1, { lines = lines, sha = sha }),
  }) and true or false
end

-- Run `fn` as the store `st`, the only actor. Returns what fn returns.
local function run_alone(S, name, st, fn)
  local out
  S.run({ { name = name, store = st, co = coroutine.create(function() out = fn() end) } })
  return out
end

-- After the cut: store C lists the comments and reads the snapshot.
-- Returns: the comments listed ({ body, sha }...), the snapshot's lines
local function reopen(S)
  local C = S.new_store(gen.rng(99), C_PID)
  return run_alone(S, 'C', C, function()
    sync.sync_data()
    local listed = {}
    for _, c in ipairs(journal.comments()) do
      table.insert(listed, { body = c.body, sha = c.anchor and c.anchor.sha })
    end
    return { listed = listed, lines = snapshots.get(SNAP_SHA) }
  end)
end

local function find_body(listed, body)
  for _, c in ipairs(listed) do
    if c.body == body then return c end
  end
end

-- Make the review and snapshots/ with an earlier add, as one store alone
local function earlier_add(S)
  local st = S.new_store(gen.rng(7), 1000)
  local ok = run_alone(S, 'E', st, function() return add_naming({ 'earlier' }, 'earlier add') end)
  assert.truthy(ok, 'the earlier add succeeded')
end

assert.run_test('power loss: an unflushed snapshot another store renamed into place: the add naming it keeps it', function()
  local saved_notify = vim.notify
  vim.notify = function() end
  for seed = 1, SEEDS do
    local S = sim_fs.new(gen.rng(seed * 7919 + 13))
    S.plan_clock(gen.rng(seed + 1000))
    S.mkdirs(sim_fs.ROOT)
    earlier_add(S)
    local A = S.new_store(gen.rng(seed + 2000), 1001)
    local B = S.new_store(gen.rng(seed + 3000), 1002)
    local snap_dir = LOC.snapshots
    local phase, b_added = 'a', nil
    local actors = {}
    -- A runs alone to its folder open, after its rename; then B alone to the end of its add
    S.only = 'A'
    S.on_step = function()
      local a, b = S.actors.A, S.actors.B
      if phase == 'a' then
        local call = S.pending.A
        if coroutine.status(a.co) == 'dead' then error('A finished without parking at its folder open', 0) end
        if call and call.op == 'open' and call.path == snap_dir then
          phase = 'b'
          S.only = 'B'
        end
      elseif phase == 'b' and coroutine.status(b.co) == 'dead' then
        phase = 'cut'
        S.on_step = nil
        S.power_loss()
      end
    end
    actors = {
      { name = 'A', store = A, co = coroutine.create(function() snapshots.put(SNAP_LINES) end) },
      { name = 'B', store = B, co = coroutine.create(function() b_added = add_naming(SNAP_LINES, 'B comment') end) },
    }
    S.run(actors)
    S.on_step, S.only = nil, nil
    assert.equals(phase, 'cut', 'seed ' .. seed .. ': the power was cut')
    assert.truthy(b_added, 'seed ' .. seed .. ': the add of B returned success')
    local got = reopen(S)
    local c = find_body(got.listed, 'B comment')
    assert.truthy(c, 'seed ' .. seed .. ': C lists the comment of B')
    assert.equals(c.sha, SNAP_SHA, 'seed ' .. seed .. ': its anchor names the snapshot')
    assert.truthy(vim.deep_equal(got.lines, SNAP_LINES), 'seed ' .. seed .. ': the snapshot holds the lines')
  end
  vim.notify = saved_notify
end)

assert.run_test('power loss: a snapshot written without fsync, as git writes it: a put and an add keep it', function()
  local saved_notify = vim.notify
  vim.notify = function() end
  for seed = 1, SEEDS do
    local S = sim_fs.new(gen.rng(seed * 7919 + 13))
    S.mkdirs(sim_fs.ROOT)
    earlier_add(S)
    S.bind(LOC.snapshots .. '/' .. SNAP_SHA, SNAP_CONTENT, true)
    local st = S.new_store(gen.rng(seed + 2000), 1001)
    local added = run_alone(S, 'A', st, function() return add_naming(SNAP_LINES, 'git comment') end)
    assert.truthy(added, 'seed ' .. seed .. ': the add returned success')
    S.power_loss()
    local got = reopen(S)
    assert.truthy(find_body(got.listed, 'git comment'), 'seed ' .. seed .. ': C lists the comment')
    assert.truthy(vim.deep_equal(got.lines, SNAP_LINES), 'seed ' .. seed .. ': the snapshot holds the lines')
  end
  vim.notify = saved_notify
end)

test_helper.cleanup_test_environment()

return assert
