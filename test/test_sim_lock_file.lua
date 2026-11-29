-- A plain file at a review's lock path, on the simulated fs
-- (test/sim_fs.lua): two production stores take seeded adds and syncs, and
-- at a seeded pick, with no lock folder and its parent made, a plain file is
-- planted at the lock path; at a later one it is removed. Every lock
-- attempt overlapping the file must return ok or the refusal (store/lock.lua
-- not_a_folder) at once, never run its function while the file is there,
-- and never touch the file. The simulator has no links: the link message is
-- tested on the disk (test_lock.lua).
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')
local check = dofile(test_helper.root .. '/test/sim_check.lua')

print('\nRunning simulated lock file tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local journal = require('review.store.journal')
local lock = require('review.store.lock')
local store = require('review.store')
local sync = require('review.store.sync')

local LOC = sim_fs.LOC
local STEPS = 12
local PIDS = { one = 1001, two = 1002 }
local PLANTED = 'my notes\n'
local REFUSAL = "The review's lock " .. LOC.lock .. ' is a file, not a folder. Remove it and try again.'
-- A refusal is at once: within a tenth of the lock's wait
local AT_ONCE_NS = check.WAIT_NS / 10

-- What the runs must reach
local COVERAGE = { 'refused', 'refused_in_flight', 'retaken' }

local function parent(path) return path:match('^(.*)/[^/]+$') end

-- One run of `seed`. Returns { trace, err, covered (the COVERAGE keys the
-- run reached) }
local function run(seed)
  local plan = gen.rng(seed * 29 + 2)
  local S = sim_fs.new(gen.rng(seed * 29 + 1))
  local res = { trace = S.trace, covered = {} }
  local plant_at = plan:int(5, 120)
  local hold = plan:int(5, 80)
  table.insert(S.trace, string.format('plan: plant a file at pick %d or after, remove it %d picks later', plant_at, hold))
  S.mkdirs(sim_fs.ROOT)
  local stores = {
    one = S.new_store(gen.rng(seed * 29 + 3), PIDS.one),
    two = S.new_store(gen.rng(seed * 29 + 4), PIDS.two),
  }
  -- state: 'before' the file, 'planted', or 'removed'; inside: the actors in
  -- lock.with_lock; acked: the bodies of the adds that returned success
  local ctx = { state = 'before', inside = {}, acked = {} }

  local function violate(why)
    if ctx.violation then return end
    ctx.violation = why
    table.insert(S.trace, 'VIOLATION: ' .. why)
  end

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

  -- Instrument the lock: the calls made by an actor (not the nested ones)
  local orig_with_lock = lock.with_lock
  lock.with_lock = function(loc, fn, st, fs)
    local me = S.actor
    if not me or ctx.inside[me] then return orig_with_lock(loc, fn, st, fs) end
    ctx.inside[me] = true
    local start, start_state = S.now_ns, ctx.state
    local r = vim.F.pack_len(pcall(orig_with_lock, loc, function(...)
      if ctx.state == 'planted' then violate(me .. ' ran its function while the file was at the lock path') end
      return fn(...)
    end, st, fs))
    ctx.inside[me] = nil
    local end_state = ctx.state
    local overlaps = start_state == 'planted' or start_state ~= end_state
    if r[1] and overlaps then
      local got, err = r[2], r[3]
      local refused = got == false and err == REFUSAL
      if refused then
        res.covered.refused = true
        ctx.refusals = (ctx.refusals or 0) + 1
        if start_state == 'before' then res.covered.refused_in_flight = true end
        local from = math.max(start, ctx.plant_ns or start)
        if S.now_ns - from > AT_ONCE_NS then
          violate(string.format('%s was refused after %.3f s', me, (S.now_ns - from) / 1e9))
        end
        if end_state == 'before' then violate(me .. ' was refused before the file was planted') end
      elseif got ~= true then
        violate(string.format('%s got %s, %s overlapping the file', me, tostring(got), tostring(err)))
      end
    end
    -- Taken again after the file was removed
    if r[1] and start_state == 'removed' and r[2] == true then res.covered.retaken = true end
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end

  -- Plant the file at the first pick at or after plant_at where no lock
  -- folder is at the path and its parent is made; remove it `hold` picks
  -- later, once a call has been refused (or two lock waits have passed, so
  -- a lock that waits instead of refusing runs into its timeout, not into
  -- the removal). While it is there, it is the file planted, unrenamed and
  -- unchanged.
  S.on_step = function()
    if ctx.state == 'before' then
      if S.picks >= plant_at and S.dirs[parent(LOC.lock)] and not S.dirs[LOC.lock] and not S.paths[LOC.lock] then
        local f = S.bind(LOC.lock, PLANTED)
        ctx.state, ctx.plant_ino, ctx.plant_ns, ctx.plant_pick = 'planted', f.ino, S.now_ns, S.picks
        table.insert(S.trace, 'plant a file at the lock path')
      end
    elseif ctx.state == 'planted' then
      local ino = S.paths[LOC.lock]
      if ino ~= ctx.plant_ino or S.files[ino].data ~= PLANTED then
        violate('the planted file was renamed, replaced or changed')
      end
      local waited = S.now_ns - ctx.plant_ns > 2 * check.WAIT_NS
      if S.picks >= ctx.plant_pick + hold and ((ctx.refusals or 0) > 0 or waited) then
        local ok, err = S.fs.unlink(LOC.lock)
        if not ok then violate('could not remove the planted file: ' .. tostring(err)) end
        ctx.state = 'removed'
        table.insert(S.trace, 'remove the file at the lock path')
      end
    end
  end

  local notify = vim.notify
  -- Refused adds are error notifications: not this test's output
  vim.notify = function() end
  local ok, err = pcall(function()
    S.run({
      { name = 'one', store = stores.one, co = coroutine.create(function() steps('one', gen.rng(seed * 29 + 6)) end) },
      { name = 'two', store = stores.two, co = coroutine.create(function() steps('two', gen.rng(seed * 29 + 7)) end) },
    })
    S.on_step = nil
    if ctx.state == 'planted' then
      -- Both stores finished inside the window: the file is still the planted one
      local ino = S.paths[LOC.lock]
      if ino ~= ctx.plant_ino or S.files[ino].data ~= PLANTED then
        violate('the planted file was renamed, replaced or changed')
      end
      assert(S.fs.unlink(LOC.lock))
      ctx.state = 'removed'
      table.insert(S.trace, 'remove the file at the lock path')
    end
    if ctx.violation then error(ctx.violation, 0) end

    -- The files hold exactly the adds that returned success, and each store
    -- lists them after a final sync
    local want_list = check.check_acked(S, ctx)
    local function bodies(list)
      local out = {}
      for _, c in ipairs(list) do table.insert(out, c.body) end
      table.sort(out)
      return table.concat(out, '\n')
    end
    local acked = {}
    for _, b in ipairs(ctx.acked) do table.insert(acked, { body = b }) end
    if bodies(want_list) ~= bodies(acked) then
      error('the files hold\n' .. bodies(want_list) .. '\nthe adds that returned success are\n' .. bodies(acked), 0)
    end
    local want = vim.inspect(want_list)
    for _, name in ipairs({ 'one', 'two' }) do
      local got
      S.run({ { name = name, store = stores[name], co = coroutine.create(function()
        sync.sync_data()
        got = vim.inspect(journal.comments())
      end) } })
      if got ~= want then error(name .. ' after a sync holds ' .. tostring(got) .. '\nthe files hold ' .. want, 0) end
    end
    if S.dirs[LOC.lock] then error('the lock folder is left', 0) end
    local prefix = LOC.lock .. '.'
    for path in pairs(S.paths) do
      if path:sub(1, #prefix) == prefix then error('a file is left beside the lock: ' .. path, 0) end
    end
    for path in pairs(S.dirs) do
      if path:sub(1, #prefix) == prefix then error('a folder is left beside the lock: ' .. path, 0) end
    end
  end)
  lock.with_lock = orig_with_lock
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

-- Property. With a plain file at the review's lock path, every lock attempt
-- overlapping it returns ok or the refusal within a tenth of the lock's
-- wait, never a timeout; no locked function runs while it is there; it is
-- never renamed or changed; and once it is removed the stores take the lock
-- again, and the files hold exactly the adds that returned success
-- (gen.oracle's).
assert.run_test('property: plain file at the lock: refused at once, never touched, and the adds that succeeded are all in the files', function()
  local traces, seen = {}, {}
  gen.check('plain file at the lock', function(seed)
    local res = run(seed)
    traces[seed] = res.trace
    if res.err then error(res.err, 0) end
    for k in pairs(res.covered) do seen[k] = (seen[k] or 0) + 1 end
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
  if (vim.env.QFR_SEED or '') == '' then
    for _, k in ipairs(COVERAGE) do
      assert.truthy((seen[k] or 0) > 0, 'some run reached ' .. k .. ': ' .. vim.inspect(seen))
    end
  end
end)

assert.run_test('plain file at the lock: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed).trace), listing(run(seed).trace), 'seed ' .. seed)
  end
end)

assert.run_test('plain file at the lock: a failure gives its seed, the steps that ran with the file among them, and the assertion', function()
  local seed
  for s = 1, 50 do
    if listing(run(s).trace):find('plant a file') then
      seed = s
      break
    end
  end
  assert.truthy(seed, 'some seed plants the file')
  local saved, trace = vim.env.QFR_SEED, nil
  vim.env.QFR_SEED = tostring(seed)
  local ok, err = pcall(gen.check, 'plain file at the lock', function(s)
    trace = run(s).trace
    error('forced', 0)
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = string.format('plain file at the lock: failed on seed %d (QFR_SEED=%d replays it)\n', seed, seed)
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(run(seed).trace), 1, true), 'lists the steps that ran')
  assert.truthy(err:find('%d+%. plant a file'), 'the file among them')
  assert.equals(err:sub(-#'forced'), 'forced', 'ends with the assertion')
end)

test_helper.cleanup_test_environment()

return assert
