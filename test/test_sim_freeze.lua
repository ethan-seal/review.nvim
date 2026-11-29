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

local config = require('review.config')
local journal = require('review.store.journal')
local lock = require('review.store.lock')
local log = require('review.log')
local segment = require('review.store.segment')
local store = require('review.store')
local sync = require('review.store.sync')

local LOC = sim_fs.LOC
local PID_FILE = LOC.lock .. '/pid'
local PROBE = sim_fs.ROOT .. '/probe'
local data_of = check.data_of
local EVENTS = LOC.events
-- store/lock.lua's WAIT_MS and the error of a timed-out attempt: today's
-- behaviour, which the lock property expects
local WAIT_NS, TIMED_OUT = check.WAIT_NS, check.TIMED_OUT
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

---------------------------------------------------------------------------
-- The lock's wall-clock age across a suspend, by example

-- A lock directory with no pid, left by a store killed before its pid write
-- (the real kill of the simulator), `age` s old once the machine suspends
-- for `suspend_ms`; then a store takes the lock alone. Returns the
-- attempt's ok and error, and how long it ran on the monotonic clock (ns).
local function take_after_suspend(age, suspend_ms)
  local S = new_sim()
  local victim = S.new_store(gen.rng(2), 1001)
  local killed
  S.on_step = function()
    local call = S.pending.one
    if not killed and call and call.op == 'open' and call.path == PID_FILE then
      killed = true
      S.kill('one')
    end
  end
  local notify = vim.notify
  vim.notify = function() end
  local ok, err = pcall(S.run, { { name = 'one', store = victim, co = coroutine.create(function()
    store.add({ filename = abs, lnum = 1, kind = 'note', body = 'killed' })
  end) } })
  vim.notify = notify
  if not ok then error(err, 0) end
  S.on_step = nil
  assert.truthy(killed, 'the store was killed before its pid write')
  assert.falsy(S.paths[PID_FILE], 'its lock has no pid')
  S.now_ns = S.now_ns + age * 1e9
  S.suspend(suspend_ms)
  local st = S.new_store(gen.rng(3), 1002)
  local t0, r = S.now_ns, nil
  S.run({ { name = 'taker', store = st, co = coroutine.create(function()
    r = vim.F.pack_len(lock.with_lock(LOC, function() return true end, st, S.fs))
  end) } })
  return r[1], r[2], S.now_ns - t0
end

assert.run_test('sim suspend: a lock with no pid 5 s old and a 10 s suspend: the first taker breaks it at once', function()
  local ok, _, took = take_after_suspend(5, 10000)
  assert.truthy(ok, 'the taker took the lock')
  assert.truthy(took < WAIT_NS / 10, 'at once, not after the wait')
end)

assert.run_test('sim suspend: a lock with no pid 5 s old and a 2 s suspend: the taker times out', function()
  local ok, err, took = take_after_suspend(5, 2000)
  assert.falsy(ok, 'the taker did not take the lock')
  assert.equals(err, TIMED_OUT, 'it times out')
  assert.truthy(took > WAIT_NS, 'after its deadline')
end)

---------------------------------------------------------------------------
-- The property: frozen store

local STEPS, MAX_BYTES = 10, 700
local PIDS = { one = 1001, two = 1002 }
-- Freezes last up to 3 s (past the lock's 1 s wait), suspends up to 60 s
-- (past the 10 s after which a lock with no pid is stale)
local MAX_FREEZE_MS, MAX_SUSPEND_MS = 3000, 60000
-- Where a freeze is aimed: the first fs call of that kind (see kinds_of)
-- the victim parks at once it has parked at `after` calls; 'any': that call
local TARGETS = { 'locked', 'locked', 'in_lock', 'pid_open', 'pid_open', 'pid_open', 'append', 'linked', 'seal', 'sync_read', 'sync_read',
  'any', 'any' }
-- What the default seeds must cover: freezes landing in each kind (locked:
-- both locks held, in_lock: inside the lock taking it, no function yet), a
-- suspend, a suspend while a store is frozen, and an add of the other store
-- that timed out on the frozen one's lock
local COVERAGE = { 'locked', 'in_lock', 'pid_open', 'append', 'linked', 'seal', 'sync_read', 'suspend',
  'suspend_while_frozen', 'peer_timed_out' }

local function seg_tmp(pid) return LOC.tmp .. '/events.tmp.' .. pid end

-- The path a pending fs call is about: its own, or its fd's
local function path_of(S, call)
  if call.path then return call.path end
  local h = call.fd and S.handles[call.fd]
  return h and h.path
end

-- The kinds of the pending fs call `call` of the actor `name`, whose pid is
-- `pid`: pid_open (opening the lock's pid file: between the lock's mkdir
-- and the pid write), append (a write to a segment), linked (removing its
-- temp, already linked to a segment), sync_read (reading a segment),
-- locked (in the locked function: both locks held), in_lock (taking or
-- releasing the lock, outside the locked function), seal (in the creation
-- of segment 2 or later)
local function kinds_of(S, ctx, name, pid, call)
  local k = {}
  if not call then return k end
  local path = path_of(S, call)
  local tmp = seg_tmp(pid)
  local is_segment = path and path:match('^' .. vim.pesc(EVENTS) .. '/%d+%.jsonl$')
  if call.op == 'open' and path == PID_FILE and call.flags == 'w' then k.pid_open = true end
  if call.op == 'write' and is_segment then k.append = true end
  if call.op == 'read' and is_segment then k.sync_read = true end
  if call.op == 'unlink' and path == tmp and S.paths[tmp] then
    for p, ino in pairs(S.paths) do
      if p ~= tmp and ino == S.paths[tmp] then k.linked = true end
    end
  end
  if ctx.in_fn[name] then k.locked = true end
  if ctx.inside[name] and not ctx.in_fn[name] then k.in_lock = true end
  if (ctx.creating[name] or 0) >= 2 then k.seal = true end
  return k
end

-- One run of `seed`: two stores take seeded adds and syncs (segments sealed
-- at MAX_BYTES), and one, the victim, is frozen at a seeded point for a
-- seeded time; in some runs the machine suspends, at a seeded moment or
-- soon after the freeze. Then each store syncs once more, and the review is
-- checked.
-- Returns { trace, err, covered (the COVERAGE keys the run covered), stepped }
local function run(seed)
  local plan = gen.rng(seed * 23 + 2)
  local S = sim_fs.new(gen.rng(seed * 23 + 1))
  local res = { trace = S.trace, covered = {}, stepped = S.stepped }
  local victim = plan:int(1, 2) == 1 and 'one' or 'two'
  local target = plan:pick(TARGETS)
  local after = plan:int(0, 150)
  -- A stall of a few hundred µs (a descheduled process), under a second, or
  -- past the lock's wait
  local size = plan:int(1, 4)
  local freeze_ms = size == 1 and plan:int(20, 400) / 1000 or (size == 2 and plan:int(1, 999) or plan:int(1000, MAX_FREEZE_MS))
  local mode = plan:pick({ 'none', 'freeze', 'pick', 'freeze' })
  local suspend_ms = plan:int(1, 2) == 1 and plan:int(1, 9999) or plan:int(10000, MAX_SUSPEND_MS)
  -- A freeze before the lock's pid write, then a long suspend: the lock
  -- directory is old on the wall clock, and no pid names its holder
  if target == 'pid_open' and plan:int(1, 2) == 1 then
    mode, suspend_ms = 'freeze', plan:int(10000, MAX_SUSPEND_MS)
    freeze_ms = plan:int(5, 150) / 1000
  end
  local suspend_after = plan:int(0, target == 'pid_open' and 3 or 40)
  local suspend_pick = plan:int(1, 200)
  table.insert(S.trace, string.format('plan: freeze %s at %s after %d calls for %g ms; suspend %s for %d ms',
    victim, target, after, freeze_ms, mode == 'none' and 'never' or (mode == 'freeze' and 'soon after' or 'at a pick'),
    suspend_ms))
  S.mkdirs(sim_fs.ROOT)
  local cache = gen.rng(seed * 23 + 14)
  local function cache_size() return cache:pick(check.CACHE_SIZES) end
  local stores = {
    one = S.new_store(gen.rng(seed * 23 + 3), PIDS.one, nil, cache_size()),
    two = S.new_store(gen.rng(seed * 23 + 4), PIDS.two, nil, cache_size()),
  }
  -- inside: the actors in lock.with_lock; in_fn: in its locked function;
  -- creating: the segment each creates; acked: the bodies of the adds that
  -- returned success; violation: the first time two were in the function
  local ctx = { inside = {}, in_fn = {}, creating = {}, acked = {} }

  local function add(name, body) check.add(S, ctx, abs, name, body) end
  local function steps(name, my)
    for i = 1, STEPS do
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

  local frozen, froze_pick, suspended
  local function victim_frozen()
    local a = S.actors[victim]
    return frozen and a.thaw ~= nil and a.thaw > S.now_ns
  end

  -- Instruments: the lock attempts and locked functions, the segments created
  local orig = { with_lock = lock.with_lock, create = segment.create }
  lock.with_lock = function(loc, fn, st, fs)
    local me = S.actor
    if not me or ctx.inside[me] then return orig.with_lock(loc, fn, st, fs) end
    ctx.inside[me] = true
    local r = vim.F.pack_len(pcall(orig.with_lock, loc, function()
      for other in pairs(ctx.in_fn) do
        if other ~= me and not ctx.violation then
          ctx.violation = string.format('%s and %s are both in the locked function', other, me)
          table.insert(S.trace, 'VIOLATION: ' .. ctx.violation)
        end
      end
      ctx.in_fn[me] = true
      local fr = vim.F.pack_len(pcall(fn))
      ctx.in_fn[me] = nil
      if not fr[1] then error(fr[2], 0) end
      return unpack(fr, 2, fr.n)
    end, st, fs))
    ctx.inside[me] = nil
    if r[1] and r[2] == false and me ~= victim and victim_frozen() and tostring(r[3]):find('Timed out', 1, true) then
      res.covered.peer_timed_out = true
    end
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end
  segment.create = function(dir, n, ...)
    local me = S.actor
    if me then ctx.creating[me] = n end
    local r = vim.F.pack_len(orig.create(dir, n, ...))
    if me then ctx.creating[me] = nil end
    return unpack(r, 1, r.n)
  end

  -- The freeze: at the first call of the target kind once `after` calls are
  -- made. Frozen between a segment's link and its temp's removal, or
  -- before the lock's pid write: before the call; between a sync's read
  -- and its next step: right after the read; else a seeded side of the call. The suspend: soon after the
  -- freeze, or at a seeded pick.
  S.on_step = function()
    local a = S.actors[victim]
    if a and not frozen and not a.killed then
      if coroutine.status(a.co) == 'dead' then
        frozen = 'missed'
        table.insert(S.trace, 'the victim finished before the freeze')
      elseif (S.calls[victim] or 0) >= after then
        local k = kinds_of(S, ctx, victim, PIDS[victim], S.pending[victim])
        if target == 'any' or k[target] then
          local when = (k.linked or k.pid_open) and 'before' or (k.sync_read and 'after') or nil
          S.freeze(victim, freeze_ms, when)
          frozen, froze_pick = true, S.picks
          for kind in pairs(k) do res.covered[kind] = true end
        end
      end
    end
    if not suspended and ((mode == 'freeze' and frozen == true and S.picks >= froze_pick + suspend_after)
        or (mode == 'pick' and S.picks >= suspend_pick)) then
      suspended = true
      res.covered.suspend = true
      if victim_frozen() then res.covered.suspend_while_frozen = true end
      S.suspend(suspend_ms)
    end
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
    if ctx.violation then error(ctx.violation, 0) end

    -- The review: the oracle's comments, holding every add that returned
    -- success, are each store's after a sync
    local want = vim.inspect(check.check_acked(S, ctx))
    local function synced()
      sync.sync_data()
      return vim.inspect(journal.comments())
    end
    for _, name in ipairs({ 'one', 'two' }) do
      local got = alone(name, stores[name], synced)
      if got ~= want then error(name .. ' after a sync holds ' .. got .. '\nthe files hold ' .. want, 0) end
    end
    -- Both stores are done: the lock is free
    if S.dirs[LOC.lock] then error('the lock directory is left', 0) end
    if S.locks[S.paths[LOC.flock]] ~= nil then error('the flock is left held', 0) end
  end)
  lock.with_lock, segment.create = orig.with_lock, orig.create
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

-- Property. While a Neovim is frozen at any fs call of a seeded run, for up
-- to 3 s, or the machine suspends for up to 60 s, two Neovims are never in
-- the locked function at once, and after a final sync each store's comments
-- are gen.oracle's of the files (never the production reducer), including
-- every add that returned success. The simulator freezes as a real kernel
-- stops a process (test/sim_fs.lua S.freeze: between calls, the monotonic
-- clock apart from a suspend).
assert.run_test('property: frozen store: no two stores are in the locked function at once, and no comment is lost', function()
  local traces, seen = {}, {}
  gen.check('frozen store', function(seed)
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

assert.run_test('frozen store: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed).trace), listing(run(seed).trace), 'seed ' .. seed)
  end
end)

assert.run_test('frozen store: a failure gives its seed, the steps that ran with the freeze among them, and the assertion', function()
  local seed
  for s = 1, 50 do
    if listing(run(s).trace):find('%d+%. freeze ') then
      seed = s
      break
    end
  end
  assert.truthy(seed, 'some seed freezes a store')
  local saved, trace = vim.env.QFR_SEED, nil
  vim.env.QFR_SEED = tostring(seed)
  local ok, err = pcall(gen.check, 'frozen store', function(s)
    trace = run(s).trace
    error('forced', 0)
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = string.format('frozen store: failed on seed %d (QFR_SEED=%d replays it)\n', seed, seed)
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(run(seed).trace), 1, true), 'lists the steps that ran')
  assert.truthy(err:find('%d+%. freeze '), 'the freeze among them')
  assert.equals(err:sub(-#'forced'), 'forced', 'ends with the assertion')
end)

test_helper.cleanup_test_environment()

return assert
