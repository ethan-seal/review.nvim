-- Two production stores (store/state.lua) writing one review at once on the
-- simulated fs (test/sim_fs.lua): each adds and syncs through the plugin's
-- store, takes its real lock and reads the other's events, while the seed
-- decides how their fs calls interleave. Each store's wait yields to the
-- scheduler and advances the simulated clock; it never sleeps.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated two-writer tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local config = require('quickfix-review.config')
local log = require('quickfix-review.log')
local segment = require('quickfix-review.store.segment')
local state = require('quickfix-review.store.state')
local store = require('quickfix-review.store')

-- The review both stores work on, laid out as a storage_file's
local FILE = '/sim/review.json'
local LOC = {
  dir = '/sim', lock = FILE .. '.lock', flock = FILE .. '.journal.lock',
  events = FILE .. '.events', snapshots = FILE .. '.snapshots', tmp = nil,
}
local STEPS, MAX_BYTES = 12, 700

-- A store on the simulation `S`: its fs, clock and wait are S's, its
-- entropy drawn from `rng`, its pid `pid`
local function new_store(S, rng, pid)
  return state.new({
    review = function() return LOC end,
    fs = S.fs,
    hrtime = function() return S.now_ns end,
    gettimeofday = function()
      local us = math.floor(S.now_ns / 1000)
      return 1700000000 + math.floor(us / 1e6), us % 1e6
    end,
    time = function() return 1700000000 + math.floor(S.now_ns / 1e9) end,
    -- Yields to the scheduler: the holder moves while this store waits
    wait = function(ms)
      S.now_ns = S.now_ns + ms * 1e6
      table.insert(S.trace, S.actor .. ' wait ' .. ms .. ' ms')
      coroutine.yield()
    end,
    random = function(n)
      local out = {}
      for i = 1, n do out[i] = string.char(rng:int(0, 255)) end
      return table.concat(out)
    end,
    pid = function() return pid end,
    pid_alive = function() return true end,
  })
end

-- One run of `seed`: two stores take seeded adds and syncs, then each syncs
-- once more. opts.max_bytes: segment_max_bytes (default MAX_BYTES);
-- opts.serial: the second store starts only once the first is done.
-- Returns { trace, contended, segments, added (bodies of the adds that
-- succeeded), listed (each store's bodies after its last sync), eids }
local function run(seed, opts)
  opts = opts or {}
  local rng = gen.rng(seed * 13 + 1)
  local S = sim_fs.new(rng)
  S.now_ns = 0
  S.mkdirs('/sim')
  local stores = { new_store(S, gen.rng(seed * 13 + 2), 1001), new_store(S, gen.rng(seed * 13 + 3), 1002) }
  local added, done = {}, {}
  local function actor(k)
    return coroutine.create(function()
      if opts.serial and k == 2 then
        while not done[1] do coroutine.yield() end
      end
      local my = gen.rng(seed * 13 + 3 + k)
      for i = 1, STEPS do
        if my:int(1, 3) == 1 then
          table.insert(S.trace, S.actor .. ' sync')
          store.all()
        else
          local body = string.format('s%d %d %s', k, i, my:hex(my:int(8, 40)))
          table.insert(S.trace, S.actor .. ' add ' .. body)
          if store.add({ filename = abs, lnum = my:int(1, 3), kind = 'note', body = body }) then
            table.insert(added, body)
            table.insert(S.trace, S.actor .. ' added ' .. body)
          end
        end
      end
      done[k] = true
    end)
  end

  local saved_max, notify = config.options.segment_max_bytes, vim.notify
  config.options.segment_max_bytes = opts.max_bytes or MAX_BYTES
  -- A contended add that times out is an error notification: not this
  -- test's output
  vim.notify = function() end
  local ok, err = pcall(function()
    S.run({ { name = 'one', co = actor(1), store = stores[1] }, { name = 'two', co = actor(2), store = stores[2] } })
    local listed = {}
    for k, s in ipairs(stores) do
      listed[k] = s:run(function()
        local bodies = {}
        for _, c in ipairs(store.all()) do table.insert(bodies, c.body) end
        return bodies
      end)
    end
    return listed
  end)
  config.options.segment_max_bytes = saved_max
  vim.notify = notify
  local res = { trace = S.trace, contended = S.contended, added = added }
  if not ok then
    res.err = err
    return res
  end
  res.listed = err
  -- The events on the simulated fs
  res.segments, res.eids = 0, {}
  for _, n in ipairs(segment.list(LOC.events, S.fs)) do
    res.segments = res.segments + 1
    local f = S.files[S.paths[segment.path(LOC.events, n)]]
    local parsed = log.parse(f.data, 0, 0, {}, segment.path(LOC.events, n))
    for _, ev in ipairs(parsed and parsed.events or {}) do table.insert(res.eids, ev.eid) end
  end
  return res
end

local function sorted(list)
  local out = vim.list_extend({}, list)
  table.sort(out)
  return table.concat(out, '\n')
end

-- The checks of one run: contention, a seal, both stores listing exactly
-- the adds that succeeded, each once, and every event ID unique
local function check(res)
  if res.err then error(res.err, 0) end
  if res.contended == 0 then error('no contention: neither store\'s flock failed and was taken later', 0) end
  if res.segments < 2 then error('no seal: ' .. res.segments .. ' segment(s)', 0) end
  if #res.added == 0 then error('no add succeeded', 0) end
  local want = sorted(res.added)
  for k, list in ipairs(res.listed) do
    if sorted(list) ~= want then
      error(string.format('store %d lists\n%s\nthe adds that succeeded are\n%s', k, sorted(list), want), 0)
    end
  end
  local seen = {}
  for _, eid in ipairs(res.eids) do
    if seen[eid] then error('event ID ' .. tostring(eid) .. ' logged twice', 0) end
    seen[eid] = true
  end
  if #res.eids ~= #res.added then
    error(string.format('%d events logged for %d adds that succeeded', #res.eids, #res.added), 0)
  end
end

local function listing(trace)
  local lines = {}
  for i, t in ipairs(trace) do lines[i] = string.format('  %d. %s', i, t) end
  return table.concat(lines, '\n')
end

assert.run_test('property: two stores adding across seals list every successful add once', function()
  local traces = {}
  gen.check('two writers', function(seed)
    local res = run(seed)
    traces[seed] = res.trace
    check(res)
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
end)

assert.run_test('two writers: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed).trace), listing(run(seed).trace), 'the same trace on seed ' .. seed)
  end
end)

assert.run_test('two writers: a run with no contention or no seal fails', function()
  local ok, err = pcall(check, run(1, { serial = true }))
  assert.falsy(ok, 'a serial run fails')
  assert.truthy(tostring(err):find('no contention', 1, true), 'for want of contention: ' .. tostring(err))
  ok, err = pcall(check, run(1, { max_bytes = 1e9 }))
  assert.falsy(ok, 'a run that never seals fails')
  assert.truthy(tostring(err):find('no seal', 1, true), 'for want of a seal: ' .. tostring(err))
end)

test_helper.cleanup_test_environment()

return assert
