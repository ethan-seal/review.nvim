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

local config = require('review.config')
local log = require('review.log')
local segment = require('review.store.segment')
local store = require('review.store')

-- The review both stores work on (sim_fs.LOC)
local LOC = sim_fs.LOC
local STEPS, MAX_BYTES = 12, 700

-- One run of `seed`: two stores take seeded adds and syncs, then each syncs
-- once more. opts.max_bytes: segment_max_bytes (default MAX_BYTES);
-- opts.serial: the second store starts only once the first is done.
-- Returns { trace, contended, segments, added (bodies of the adds that
-- succeeded), listed (each store's bodies after its last sync), eids }
local function run(seed, opts)
  opts = opts or {}
  local rng = gen.rng(seed * 13 + 1)
  local S = sim_fs.new(rng)
  S.plan_clock(gen.rng(seed * 13 + 6))
  S.mkdirs(sim_fs.ROOT)
  local stores = { S.new_store(gen.rng(seed * 13 + 2), 1001), S.new_store(gen.rng(seed * 13 + 3), 1002) }
  local added, done = {}, {}
  local function actor(k)
    return coroutine.create(function()
      if opts.serial and k == 2 then
        while not done[1] do S.spin() end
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
  local res = { trace = S.trace, contended = S.contended, added = added, stepped = S.stepped }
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
  local steps = {}
  gen.check('two writers', function(seed)
    local res = run(seed)
    traces[seed] = res.trace
    vim.list_extend(steps, res.stepped)
    check(res)
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
  if (vim.env.QFR_SEED or '') == '' then
    local missing = sim_fs.missing_steps(steps)
    assert.equals(0, #missing, 'the seeds\' clock steps never were: ' .. table.concat(missing, ', '))
  end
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

-- A simulated store with its folder made, and its fs
local function sim_store()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(sim_fs.ROOT)
  return S, S.new_store(gen.rng(2), 1001)
end

local function perms(S, path) return bit.band(S.fs.stat(path).mode, 511) end

assert.run_test('simulated fs: atomic_write of a new file, then over it', function()
  local storage = require('review.storage')
  local S, st = sim_store()
  local path = '/sim/out.txt'
  local ok, err = st:run(storage.atomic_write, path, 'first', nil, S.fs)
  assert.truthy(ok, 'written: ' .. tostring(err))
  assert.equals(perms(S, path), tonumber('644', 8), 'a new file is 0644')
  assert.equals(S.files[S.paths[path]].data, 'first', 'the bytes')
  ok, err = st:run(storage.atomic_write, path, 'second', nil, S.fs)
  assert.truthy(ok, 'rewritten: ' .. tostring(err))
  assert.equals(S.files[S.paths[path]].data, 'second', 'the new bytes')
  assert.equals(perms(S, path), tonumber('644', 8), 'still 0644')
  assert.equals(vim.uv.fs_stat('/sim'), nil, '/sim does not exist on disk')
end)

assert.run_test('simulated fs: fchmod sets the mode of an open file', function()
  local S = sim_store()
  local fd = S.fs.open('/sim/f', 'w', 420)
  assert.truthy(fd, 'opened')
  local before = S.fs.stat('/sim/f').ctime
  assert.truthy(S.fs.fchmod(fd, tonumber('600', 8)), 'fchmod succeeds')
  assert.equals(perms(S, '/sim/f'), tonumber('600', 8), 'stat shows 0600')
  local after = S.fs.stat('/sim/f').ctime
  assert.truthy(after.sec > before.sec or after.nsec > before.nsec, 'ctime stamped')
  S.fs.close(fd)
end)

assert.run_test('simulated fs: realpath of a missing path is nil and ENOENT', function()
  local S = sim_store()
  local real, err, code = S.fs.realpath('/sim/missing')
  assert.equals(real, nil, 'nil')
  assert.truthy(err, 'with an error')
  assert.equals(code, 'ENOENT', 'ENOENT')
  assert.equals(S.fs.realpath('/sim/'), '/sim', 'an existing path loses its trailing slashes')
  assert.equals(vim.uv.fs_stat('/sim'), nil, '/sim does not exist on disk')
end)

local function sim_snapshot_path(sha) return sim_fs.LOC.snapshots .. '/' .. sha end

assert.run_test('simulated fs: snapshots put and get stay on the simulated fs', function()
  local snapshots = require('review.snapshots')
  local S, st = sim_store()
  local lines = { 'alpha', 'beta' }
  local sha, err = st:run(snapshots.put, lines)
  assert.truthy(sha, 'put: ' .. tostring(err))
  local ino = S.paths[sim_snapshot_path(sha)]
  assert.truthy(ino, 'the snapshot is in the simulator under LOC.snapshots')
  assert.equals(S.files[ino].data, 'alpha\nbeta\n', 'its bytes')
  assert.equals(vim.uv.fs_stat('/sim'), nil, '/sim does not exist on disk')
  assert.truthy(vim.deep_equal(st:run(snapshots.get, sha), lines), 'get gives the lines back')
end)

assert.run_test('simulated fs: a snapshot already right is kept as it is', function()
  local snapshots = require('review.snapshots')
  local S, st = sim_store()
  local sha = vim.fn.sha256('alpha\nbeta\n')
  S.mkdirs(LOC.snapshots)
  local f = S.bind(sim_snapshot_path(sha), 'alpha\nbeta\n')
  local before = S.fs.stat(sim_snapshot_path(sha))
  local got, err = st:run(snapshots.put, { 'alpha', 'beta' })
  assert.equals(got, sha, 'put returns its sha: ' .. tostring(err))
  local after = S.fs.stat(sim_snapshot_path(sha))
  assert.equals(after.ino, before.ino, 'same inode')
  assert.equals(S.paths[sim_snapshot_path(sha)], f.ino, 'still bound to the same file')
  assert.truthy(vim.deep_equal(after.ctime, before.ctime), 'ctime untouched')
end)

assert.run_test('simulated fs: a snapshot with wrong bytes is rewritten, keeping its mode', function()
  local snapshots = require('review.snapshots')
  local S, st = sim_store()
  local sha = vim.fn.sha256('alpha\nbeta\n')
  local path = sim_snapshot_path(sha)
  S.mkdirs(LOC.snapshots)
  local f = S.bind(path, 'ALPHA\nbeta\n')
  f.mode = tonumber('600', 8)
  local got, err = st:run(snapshots.put, { 'alpha', 'beta' })
  assert.equals(got, sha, 'put returns its sha: ' .. tostring(err))
  assert.equals(S.files[S.paths[path]].data, 'alpha\nbeta\n', 'the right bytes')
  assert.equals(perms(S, path), tonumber('600', 8), 'still 0600')
end)

assert.run_test('simulated fs: a put in an in-repo review seeds local/.gitignore and leaves no temp', function()
  local snapshots = require('review.snapshots')
  local location = require('review.store.location')
  local state = require('review.store.state')
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim/repo')
  local loc = location.repo_location('/sim/repo/.review')
  local st = state.new({ review = function() return loc end, fs = S.fs })
  local sha, err = st:run(snapshots.put, { 'alpha', 'beta' })
  assert.truthy(sha, 'put: ' .. tostring(err))
  local path = loc.snapshots .. '/' .. sha
  assert.equals(S.files[S.paths[path]].data, 'alpha\nbeta\n', 'the snapshot is in the simulator')
  assert.equals(S.files[S.paths[loc.dir .. '/local/.gitignore']].data, '*\n', 'local/.gitignore seeded')
  assert.equals(#S.fs.list(loc.tmp), 0, 'no temp left in local/tmp')
  assert.equals(vim.uv.fs_stat('/sim'), nil, '/sim does not exist on disk')
end)

assert.run_test('file.disk.rmtree: a tree is gone, a symlink in it unlinked and its target kept', function()
  local file = require('review.file')
  local base = vim.fn.tempname() .. '-rmtree'
  local outside = base .. '/outside'
  local tree = base .. '/tree'
  vim.fn.mkdir(outside, 'p')
  vim.fn.mkdir(tree .. '/a/b', 'p')
  for _, p in ipairs({ outside .. '/keep', tree .. '/top', tree .. '/a/mid', tree .. '/a/b/deep' }) do
    local fh = io.open(p, 'wb')
    fh:write('x')
    fh:close()
  end
  assert.truthy(vim.uv.fs_symlink(outside, tree .. '/a/link'), 'the link is made')
  assert.equals(file.disk.lstat(tree .. '/a/link').type, 'link', 'lstat does not follow it')
  assert.equals(file.disk.stat(tree .. '/a/link').type, 'directory', 'stat does')

  assert.equals(file.disk.rmtree(tree), true, 'removed')
  assert.falsy(vim.uv.fs_lstat(tree), 'the tree is gone')
  assert.truthy(vim.uv.fs_stat(outside .. '/keep'), 'the dir the link pointed at keeps its file')
  local ok, _, name = file.disk.rmtree(tree)
  assert.falsy(ok, 'a missing path: nil')
  assert.equals(name, 'ENOENT', 'and its error name')
  vim.fn.delete(base, 'rf')
end)

assert.run_test('simulated fs: rmtree removes a tree one unlink or rmdir per entry', function()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim/tree/a/b')
  S.bind('/sim/tree/top', 'x')
  S.bind('/sim/tree/a/mid', 'x')
  S.bind('/sim/tree/a/b/deep', 'x')
  assert.equals(S.fs.lstat('/sim/tree/top').type, 'file', 'lstat of a file')
  assert.equals(S.fs.lstat('/sim/tree/a').type, 'directory', 'lstat of a dir')
  local from = #S.trace
  assert.equals(S.fs.rmtree('/sim/tree'), true, 'removed')
  local removals = 0
  for i = from + 1, #S.trace do
    if S.trace[i]:find('^main unlink ') or S.trace[i]:find('^main rmdir ') then removals = removals + 1 end
  end
  assert.equals(removals, 6, 'one unlink or rmdir per entry: 3 files and tree, a, b')
  assert.falsy(S.dirs['/sim/tree'] or S.dirs['/sim/tree/a'] or S.dirs['/sim/tree/a/b'], 'the dirs are gone')
  assert.falsy(S.paths['/sim/tree/top'] or S.paths['/sim/tree/a/mid'] or S.paths['/sim/tree/a/b/deep'], 'the files are gone')
  local ok, _, code = S.fs.rmtree('/sim/tree')
  assert.falsy(ok, 'a missing path: nil')
  assert.equals(code, 'ENOENT', 'and its error name')
end)

assert.run_test('simulated fs: a store sweeps dead pids\' temps and staging dir through its fs', function()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(LOC.events)
  S.mkdirs(LOC.tmp)
  local st = S.new_store(gen.rng(2), 1001)
  local dead = 4194303
  while log.pid_alive(dead) and dead > 1 do dead = dead - 1 end
  assert.falsy(log.pid_alive(dead), 'found a dead pid')
  local mine = vim.uv.os_getpid()
  local old_refs = LOC.events .. '/000001.refs.tmp.' .. dead
  local old_tmp = LOC.tmp .. '/events.tmp.' .. dead
  local old_live = LOC.tmp .. '/other.tmp.' .. mine
  local staging = LOC.tmp .. '/events.adopt-' .. dead
  for _, p in ipairs({ old_refs, old_tmp, old_live }) do S.bind(p, 'x') end
  S.mkdirs(staging .. '/sub')
  S.bind(staging .. '/file', 'x')
  S.bind(staging .. '/sub/deep', 'x')
  S.step(3700 * 1000)
  local recent = LOC.tmp .. '/recent.tmp.' .. dead
  S.bind(recent, 'x')

  st:run(store.sweep_tmp)
  assert.falsy(S.paths[old_refs], 'dead pid\'s day-old temp in events/: removed')
  assert.falsy(S.paths[old_tmp], 'dead pid\'s temp in local/tmp: removed')
  assert.falsy(S.dirs[staging] or S.dirs[staging .. '/sub'], 'dead pid\'s staging dir: removed')
  assert.falsy(S.paths[staging .. '/file'] or S.paths[staging .. '/sub/deep'], 'and what it held')
  assert.truthy(S.paths[old_live], 'this Neovim\'s pid: kept')
  assert.truthy(S.paths[recent], 'under an hour old: kept')
  assert.equals(vim.uv.fs_stat('/sim'), nil, '/sim does not exist on disk')
end)

test_helper.cleanup_test_environment()

return assert
