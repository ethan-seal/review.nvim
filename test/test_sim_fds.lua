-- Opens failing at a descriptor limit on the simulated fs
-- (test/sim_fs.lua): a Neovim at its open-file limit (EMFILE), or the
-- machine at its own (ENFILE), fails every open until the limit lifts; the
-- review the stores keep is then checked over seeded runs.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')
local check = dofile(test_helper.root .. '/test/sim_check.lua')

print('\nRunning simulated descriptor limit tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local config = require('review.config')
local journal = require('review.store.journal')
local lock = require('review.store.lock')
local snapshots = require('review.snapshots')
local store = require('review.store')
local sync = require('review.store.sync')

local LOC = sim_fs.LOC
local EVENTS = LOC.events
local PID_FILE = LOC.lock .. '/pid'
local data_of = check.data_of

local DIR = sim_fs.ROOT .. '/files'

---------------------------------------------------------------------------
-- The simulator's descriptor limit, by example

-- The simulation with its repo and a folder of files made
local function new_sim()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(DIR)
  return S
end

-- Run each fn(S) as an actor of its own, named by its key ('a', 'b': the
-- actors' order is the key order), to the end
local function run_actors(S, fns)
  local names = vim.tbl_keys(fns)
  table.sort(names)
  local actors = {}
  for _, n in ipairs(names) do
    table.insert(actors, { name = n, co = coroutine.create(function() fns[n](S) end) })
  end
  S.run(actors)
end

-- What an open must leave as it was: the clock, the next inode and
-- descriptor, the folder's stamps, its entries and the open descriptors
local function fingerprint(S)
  local d = S.dirs[DIR]
  local fds = vim.tbl_keys(S.handles)
  table.sort(fds)
  local paths = vim.tbl_keys(S.paths)
  table.sort(paths)
  return vim.inspect({ now = S.now_ns, ino = S.next_ino, fd = S.next_fd, mtime = d.mtime, ctime = d.ctime,
    fds = fds, paths = paths })
end

assert.run_test('sim fds: a victim at limit 0: its create-open fails EMFILE, makes no file and moves no stamp or clock', function()
  local S = new_sim()
  S.limit_fds(0, 100, 'a')
  local before, r = fingerprint(S), nil
  run_actors(S, { a = function(S)
    r = vim.F.pack_len(S.fs.open(DIR .. '/new', 'wx', 420))
  end })
  assert.equals(r[1], nil, 'no descriptor')
  assert.equals(r[3], 'EMFILE', 'the code')
  assert.equals(r[2], 'EMFILE: ' .. DIR .. '/new', 'the code and the path')
  assert.falsy(S.paths[DIR .. '/new'], 'no file is made')
  assert.equals(fingerprint(S), before, 'no stamp, clock, inode or descriptor moved')
  assert.length(S.fd_failures, 1, 'the failed open is recorded')
  assert.equals(vim.inspect(S.fd_failures[1]),
    vim.inspect({ actor = 'a', path = DIR .. '/new', flags = 'wx', code = 'EMFILE' }), 'with its actor, path, flags and code')
  local text = table.concat(S.trace, '\n')
  assert.truthy(text:find('a open new wx -> EMFILE', 1, true), 'traced: ' .. text)
end)

assert.run_test('sim fds: at limit 1 holding one descriptor, the second open fails, a read on the first works, and after a close an open succeeds', function()
  local S = new_sim()
  S.bind(DIR .. '/one', 'hello\n')
  S.bind(DIR .. '/two', 'world\n')
  S.limit_fds(1, 100, 'a')
  local seen = {}
  run_actors(S, { a = function(S)
    local fs = S.fs
    seen.first = fs.open(DIR .. '/one', 'r', 0)
    seen.second = vim.F.pack_len(fs.open(DIR .. '/two', 'r', 0))
    seen.read = fs.read(seen.first, 100, 0)
    seen.fstat = fs.fstat(seen.first)
    seen.flock = fs.flock(seen.first, 6)
    seen.fsync = fs.fsync(seen.first)
    seen.closed = fs.close(seen.first)
    seen.third = fs.open(DIR .. '/two', 'r', 0)
  end })
  assert.truthy(seen.first, 'the first open succeeds')
  assert.equals(seen.second[1], nil, 'the second fails')
  assert.equals(seen.second[3], 'EMFILE', 'with EMFILE')
  assert.equals(seen.read, 'hello\n', 'a read on the first works')
  assert.equals(seen.fstat.size, 6, 'so does an fstat')
  assert.truthy(seen.flock, 'a flock')
  assert.truthy(seen.fsync, 'an fsync')
  assert.truthy(seen.closed, 'and a close')
  assert.truthy(seen.third, 'after the close an open succeeds')
end)

assert.run_test('sim fds: a directory descriptor counts, and the limit is checked before the path', function()
  local S = new_sim()
  S.limit_fds(1, 100, 'a')
  local seen = {}
  run_actors(S, { a = function(S)
    seen.dir = S.fs.open(DIR, 'r', 0)
    seen.missing = vim.F.pack_len(S.fs.open(DIR .. '/missing', 'r', 0))
    seen.create = vim.F.pack_len(S.fs.open(DIR .. '/made', 'w', 420))
  end })
  assert.truthy(seen.dir, 'the directory opens')
  assert.equals(seen.missing[3], 'EMFILE', 'a missing path fails EMFILE, not ENOENT')
  assert.equals(seen.create[3], 'EMFILE', 'a create fails EMFILE')
  assert.falsy(S.paths[DIR .. '/made'], 'and makes no file')
end)

assert.run_test('sim fds: only the victim fails, counting only its own descriptors', function()
  local S = new_sim()
  S.bind(DIR .. '/f', 'x\n')
  S.limit_fds(1, 100, 'a')
  local seen = {}
  run_actors(S, {
    a = function(S)
      seen.a1 = S.fs.open(DIR .. '/f', 'r', 0)
      seen.a2 = vim.F.pack_len(S.fs.open(DIR .. '/f', 'r', 0))
    end,
    b = function(S)
      seen.b1 = S.fs.open(DIR .. '/f', 'r', 0)
      seen.b2 = S.fs.open(DIR .. '/f', 'r', 0)
    end,
  })
  assert.truthy(seen.a1, 'the victim\'s first open succeeds')
  assert.equals(seen.a2[3], 'EMFILE', 'its second fails')
  assert.truthy(seen.b1 and seen.b2, 'another actor\'s opens succeed')
end)

assert.run_test('sim fds: with no victim, ENFILE fails another actor\'s open while all actors together hold the limit', function()
  local S = new_sim()
  S.bind(DIR .. '/f', 'x\n')
  S.limit_fds(1, 100)
  local seen = {}
  local held = false
  run_actors(S, {
    a = function(S)
      seen.a = S.fs.open(DIR .. '/f', 'r', 0)
      held = true
    end,
    b = function(S)
      while not held do coroutine.yield() end
      seen.b = vim.F.pack_len(S.fs.open(DIR .. '/f', 'r', 0))
    end,
  })
  assert.truthy(seen.a, 'the first open, with none held, succeeds')
  assert.equals(seen.b[1], nil, 'the other actor\'s open fails')
  assert.equals(seen.b[3], 'ENFILE', 'with ENFILE')
  assert.equals(S.fd_failures[1].actor, 'b', 'recorded with its actor')
end)

assert.run_test('sim fds: after the limit\'s time the opens succeed, and a power cut clears it', function()
  local S = new_sim()
  S.bind(DIR .. '/f', 'x\n')
  local st = S.new_store(gen.rng(2), 1001)
  S.limit_fds(0, 5, 'a')
  local seen = {}
  S.run({ { name = 'a', store = st, co = coroutine.create(function()
    seen.during = vim.F.pack_len(S.fs.open(DIR .. '/f', 'r', 0))
    st.services.wait(10)
    seen.after = S.fs.open(DIR .. '/f', 'r', 0)
  end) } })
  assert.equals(seen.during[3], 'EMFILE', 'fails during the limit')
  assert.truthy(seen.after, 'succeeds after its 5 ms')

  S.limit_fds(0, 100, 'b')
  S.power_loss()
  assert.equals(S.fd_limit, nil, 'a power cut clears the limit')
  local ok
  S.run({ { name = 'b', co = coroutine.create(function() ok = S.fs.open(DIR .. '/f', 'r', 0) end) } })
  assert.truthy(ok, 'an open after the cut succeeds')
end)

---------------------------------------------------------------------------
-- The property: fd exhaustion

local STEPS, MAX_BYTES = 10, 700
local PIDS = { one = 1001, two = 1002 }
-- The leftover locks' pids: a dead Neovim's, and a live one's that has no
-- store (it leaves the process table at a seeded pick)
local DEAD_PID, LIVE_PID = 999, 1500
-- A folder beside the lock, `<lock>.<8 hex>.tmp.<pid>`: the one a taker
-- publishes its lock from
local PRIVATE = '^' .. vim.pesc(LOC.lock) .. '%.%x%x%x%x%x%x%x%x%.tmp%.%d+'
local function private_pid_path(path) return path ~= nil and path:match(PRIVATE .. '/pid$') ~= nil end
-- The error of cw9s: a lock's own pid that could not be read
local UNREADABLE = 'Could not read ' .. LOC.lock .. '/pid'

-- The kind of the open of `path` with `flags` (the plugin's opens, told
-- apart by path and flags), or nil for one that is none of them
local function open_kind(S, path, flags)
  if path == nil then return nil end
  if path == LOC.flock then return 'flock_file' end
  if path == PID_FILE and flags == 'r' then return 'pid_read' end
  if flags == 'w' and private_pid_path(path) then return 'pid_write' end
  local tmp_name = path:sub(1, #LOC.tmp + 1) == LOC.tmp .. '/' and path:sub(#LOC.tmp + 2)
  if tmp_name and flags == 'wx' and tmp_name:match('^%.git%a+%.tmp%.%d+$') then return 'marker_temp' end
  if tmp_name and flags == 'wx' and tmp_name:match('^events%.tmp%.%d+$') then return 'segment_temp' end
  local snap = tmp_name and flags == 'w' and tmp_name:match('^(%x+)%.tmp%.%d+$')
  if snap and #snap == 64 then return 'snapshot_temp' end
  if path:match('^' .. vim.pesc(EVENTS) .. '/%d+%.jsonl$') then
    if flags == 'a+' then return 'segment_append' end
    if flags == 'r' then return 'segment_read' end
  end
  local name = path:sub(1, #LOC.snapshots + 1) == LOC.snapshots .. '/' and path:sub(#LOC.snapshots + 2)
  if name and #name == 64 and flags == 'r' then return 'snapshot' end
  if flags == 'r' and S.dirs[path] ~= nil then return 'folder_fsync' end
  return nil
end

-- Where a limit is aimed: the first open of that kind (see open_kind) once
-- the stores have parked at `after` calls; 'any': any open. The kinds the
-- default seeds must have failed, with the lock's
local KINDS = { 'flock_file', 'pid_read', 'pid_write', 'marker_temp', 'segment_append', 'segment_temp',
  'segment_read', 'snapshot', 'snapshot_temp', 'folder_fsync' }
local TARGETS = vim.list_extend(vim.list_extend({}, KINDS),
  { 'pid_read', 'pid_read', 'pid_write', 'segment_read', 'snapshot', 'any', 'any' })
-- What the default seeds must cover: a failed open of each kind, a pid
-- read failed in an attempt on a leftover lock (a whole pid file), the
-- error of an own pid that stayed unreadable reaching the caller, an ENFILE
local COVERAGE = vim.list_extend({ 'pid_read_failed_leftover', 'unreadable_reported', 'enfile' },
  vim.tbl_map(function(k) return 'failed_' .. k end, KINDS))

-- One run of `seed`: two stores take seeded adds, syncs and snapshot puts
-- on a review (segments sealed at MAX_BYTES), in some runs beside a lock a
-- Neovim left. At a seeded call of a seeded kind of open a seeded limit
-- starts (EMFILE for one store, or ENFILE for the machine); when the
-- limits lift and the stores are done, the review is checked.
-- Returns { trace, err, covered (the COVERAGE keys the run covered) }
local function run(seed)
  local plan = gen.rng(seed * 29 + 2)
  local S = sim_fs.new(gen.rng(seed * 29 + 1))
  local res = { trace = S.trace, covered = {} }
  local target = plan:pick(TARGETS)
  local after = target == 'marker_temp' and 0 or plan:int(0, 150)
  local limit = plan:int(0, 2)
  local size = plan:int(1, 3)
  local ms = size == 1 and plan:int(1, 50) or (size == 2 and plan:int(50, 900) or plan:int(1000, 3000))
  local aim = plan:pick({ 'caller', 'caller', 'caller', 'other', 'machine' })
  local leftover = plan:pick({ 'none', 'none', 'dead', 'dead', 'live', 'live', 'empty' })
  local leaves = plan:int(5, 400)
  table.insert(S.trace, string.format('plan: at %s after %d calls, %s limit %d for %d ms; leftover lock: %s', target,
    after, aim == 'machine' and 'machine-wide' or ('on the ' .. aim), limit, ms, leftover))
  S.mkdirs(sim_fs.ROOT)

  -- The lock a Neovim left: a dead one's, a live one's (whole pid files), or
  -- an empty folder
  local planted
  if leftover ~= 'none' then
    S.mkdirs(LOC.lock)
    local pid = leftover == 'dead' and DEAD_PID or (leftover == 'live' and LIVE_PID or nil)
    if pid then S.bind(PID_FILE, pid .. '\n') end
    if leftover == 'live' then S.alive[LIVE_PID] = true end
    planted = { kind = leftover, pid = pid, ino = S.dirs[LOC.lock].ino, bytes = pid and (pid .. '\n') or nil }
  end

  -- The snapshot cache sizes and the steps that load snapshots in a live
  -- store come from a generator of their own, never a store's rng (its bytes
  -- are the store's entropy)
  local cache = gen.rng(seed * 29 + 14)
  local function cache_size() return cache:pick(check.CACHE_SIZES) end
  local stores = {
    one = S.new_store(gen.rng(seed * 29 + 3), PIDS.one, nil, cache_size()),
    two = S.new_store(gen.rng(seed * 29 + 4), PIDS.two, nil, cache_size()),
  }
  -- inside: the actors in lock.with_lock; in_fn: in its locked function;
  -- acked: the bodies of the adds that returned success; attempts: each
  -- actor's outermost lock call in progress; last_read: how its last read of
  -- the lock's pid file ended; notes: what vim.notify was given; puts: the
  -- snapshots snapshots.put returned
  local ctx = { inside = {}, in_fn = {}, acked = {}, snap_rng = gen.rng(seed * 29 + 13), attempts = {},
    last_read = {}, notes = {}, puts = {} }
  -- The first thing a run found wrong, raised at the next pick
  local function fail(msg)
    if ctx.failure then return end
    ctx.failure = msg
    table.insert(S.trace, 'VIOLATION: ' .. msg)
  end
  -- Raise it, and two stores found in the locked function at once (traced by
  -- check.track_locked)
  local function raise_failure()
    ctx.failure = ctx.failure or ctx.violation
    if ctx.failure then error(ctx.failure, 0) end
  end

  local function add(name, body) check.add(S, ctx, abs, name, body) end
  -- snapshots.get of every acknowledged snapshot, under a limit that may
  -- hold: nil or the lines saved, never a corruption warning
  local function soft_gets(name)
    local snaps = check.acked_snapshots(ctx)
    if #snaps == 0 then return end
    table.insert(S.trace, name .. ' get ' .. #snaps .. ' snapshots')
    local from = #ctx.notes + 1
    for _, a in ipairs(snaps) do
      local got = stores[name]:run(snapshots.get, a.sha)
      if got and snapshots.canonical(got) ~= snapshots.canonical(a.lines) then
        fail(name .. ' got ' .. vim.inspect(got) .. ' for the snapshot ' .. a.sha .. ', saved from ' .. vim.inspect(a.lines))
      end
    end
    for i = from, #ctx.notes do
      if ctx.notes[i].msg:find('corrupt', 1, true) then fail('a get warned: ' .. ctx.notes[i].msg) end
    end
  end
  local function steps(name, my)
    for i = 1, STEPS do
      if cache:int(1, 4) == 1 then soft_gets(name) end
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

  -- Whether the leftover lock is still there as it was left: its folder and
  -- its pid bytes
  local function planted_in_place()
    local d = S.dirs[LOC.lock]
    return planted ~= nil and type(d) == 'table' and d.ino == planted.ino and data_of(S, PID_FILE) == planted.bytes
  end
  local function names_pid(pid)
    return S.dirs[LOC.lock] ~= nil and data_of(S, PID_FILE) == pid .. '\n'
  end
  local function whole_planted() return planted ~= nil and planted.pid ~= nil end

  -- The reads of the lock's pid file: how each ended (an ENOENT answers: it
  -- worked), and, in an attempt on the leftover lock, whether one failed
  local open = S.fs.open
  S.fs.open = function(path, flags, mode)
    local fd, err, code = open(path, flags, mode)
    local me = S.actor
    if me and path == PID_FILE and flags == 'r' then
      ctx.last_read[me] = (fd or code == 'ENOENT') and 'worked' or 'failed'
      local at = ctx.attempts[me]
      if at and not fd and code ~= 'ENOENT' and at.whole and planted_in_place() then at.read_failed = true end
    end
    return fd, err, code
  end
  -- The leftover lock a rename or an rmdir aims at, by whoever: a running
  -- Neovim's is never broken, and a whole pid file is moved or removed, or
  -- tried for, only by one whose last read of it worked
  local function lock_removal(me, aimed)
    if not planted or planted.gone then return end
    local gone = not planted_in_place()
    if gone then planted.gone = true end
    if gone then table.insert(S.trace, string.format('%s removed the leftover lock', me)) end
    if not whole_planted() or not aimed then return end
    if gone and S.alive[planted.pid] then
      fail(string.format('%s broke the lock of the running pid %d', me, planted.pid))
    elseif ctx.last_read[me] ~= 'worked' then
      fail(string.format('%s %s the leftover lock without a read of its pid file that worked', me,
        gone and 'removed' or 'tried to remove'))
    end
  end
  for _, op in ipairs({ 'rename', 'rmdir' }) do
    local call = S.fs[op]
    S.fs[op] = function(a, ...)
      local r = vim.F.pack_len(call(a, ...))
      if S.actor then lock_removal(S.actor, a == LOC.lock) end
      return unpack(r, 1, r.n)
    end
  end

  -- The lock attempts: a store inside the locked function is never beside
  -- another (check.track_locked), the state an outermost call starts from
  -- is noted, and its end is checked
  local function reported(me, at, r)
    if r[1] and r[2] == false and tostring(r[3]):find(UNREADABLE, 1, true) then return true end
    for i = at.notes_from, #ctx.notes do
      local n = ctx.notes[i]
      if n.actor == me and n.level == vim.log.levels.ERROR and n.msg:find(UNREADABLE, 1, true) then return true end
    end
    return false
  end
  local function attempt_ended(me, r)
    local at = ctx.attempts[me]
    ctx.attempts[me] = nil
    if not r[1] then return end
    local err = r[2] ~= true and tostring(r[3]) or nil
    -- A lock naming the store after its call: the error of cw9s reached the
    -- caller (returned before the function, notified after), unless the
    -- lock was already so, unchanged, when the call began
    local said = reported(me, at, r)
    if said then res.covered.unreadable_reported = true end
    local d = S.dirs[LOC.lock]
    if names_pid(at.pid) and not (at.named_me and type(d) == 'table' and d.ino == at.lock_ino) and not said then
      fail(string.format('after %s\'s lock call the lock names its pid %d, and no error of its unreadable pid file was reported',
        me, at.pid))
    end
    if not at.planted then return end
    local refused = err ~= nil and (err == check.timed_out(LOC) or err:sub(1, #('Could not lock ' .. LOC.lock .. ':'))
      == 'Could not lock ' .. LOC.lock .. ':')
    if at.read_failed then
      res.covered.pid_read_failed_leftover = true
      if planted_in_place() and not refused then
        fail(string.format('%s\'s pid read of the leftover lock failed, and its attempt ended %s, the lock as it was', me,
          err and err or 'ok'))
      end
    end
    -- A lock naming a running store other than the taker: refused or timed out, unchanged
    if whole_planted() and at.alive and S.alive[planted.pid] and planted_in_place() then
      if not (err and (err:find('Timed out waiting for the lock ', 1, true) or err:sub(1, 15) == 'Could not lock ')) then
        fail(string.format('%s\'s attempt on the lock of the running pid %d ended %s', me, planted.pid, err or 'ok'))
      end
    end
    if whole_planted() and S.alive[planted.pid] and not planted_in_place() then
      fail(string.format('the lock of the running pid %d was moved or removed', planted.pid))
    end
  end
  local untrack = check.track_locked(S, ctx, attempt_ended)
  local tracked = lock.with_lock
  lock.with_lock = function(loc, fn, st, fs)
    local me = S.actor
    if me and not ctx.inside[me] then
      local d = S.dirs[LOC.lock]
      local at = { pid = st.services.pid(), notes_from = #ctx.notes + 1, whole = whole_planted() and planted_in_place(),
        lock_ino = type(d) == 'table' and d.ino or nil, alive = planted and planted.pid and S.alive[planted.pid] }
      at.planted = planted_in_place()
      at.named_me = names_pid(at.pid)
      ctx.attempts[me] = at
      ctx.last_read[me] = nil
    end
    return tracked(loc, fn, st, fs)
  end
  local orig_put, orig_notify = snapshots.put, vim.notify
  snapshots.put = function(...)
    local sha, err = orig_put(...)
    if sha then ctx.puts[sha] = true end
    return sha, err
  end

  -- The limit: at the first open of the target kind once `after` calls are
  -- made. The leftover live pid leaves at a seeded pick. At every pick each
  -- store in the locked function has the lock naming it.
  local started
  S.on_step = function()
    raise_failure()
    if planted and planted.kind == 'live' and S.alive[LIVE_PID] and S.picks >= leaves then
      S.alive[LIVE_PID] = nil
      table.insert(S.trace, 'pid ' .. LIVE_PID .. ' exits')
    end
    for name, pid in pairs(PIDS) do
      if ctx.in_fn[name] and not names_pid(pid) then
        fail(string.format('%s is in the locked function, but the lock holds %s', name,
          vim.inspect(data_of(S, PID_FILE))))
      end
    end
    raise_failure()
    if started then return end
    local calls, hit = 0, nil
    for _, name in ipairs({ 'one', 'two' }) do
      calls = calls + (S.calls[name] or 0)
      local call = S.pending[name]
      local a = S.actors[name]
      if call and call.op == 'open' and a and coroutine.status(a.co) ~= 'dead' and not hit then
        if target == 'any' or open_kind(S, call.path, call.flags) == target then hit = name end
      end
    end
    if not hit or calls < after then return end
    started = true
    local victim = aim == 'caller' and hit or (aim == 'other' and (hit == 'one' and 'two' or 'one') or nil)
    S.limit_fds(limit, ms, victim)
  end

  local saved_max = config.options.segment_max_bytes
  config.options.segment_max_bytes = MAX_BYTES
  vim.notify = function(msg, level) table.insert(ctx.notes, { actor = S.actor, msg = tostring(msg), level = level }) end
  local ok, err = pcall(function()
    S.run({
      { name = 'one', store = stores.one, co = coroutine.create(function() steps('one', gen.rng(seed * 29 + 6)) end) },
      { name = 'two', store = stores.two, co = coroutine.create(function() steps('two', gen.rng(seed * 29 + 7)) end) },
    })
    S.on_step = nil
    raise_failure()
    for _, f in ipairs(S.fd_failures) do
      local k = open_kind(S, f.path, f.flags)
      if k then res.covered['failed_' .. k] = true end
      if f.code == 'ENFILE' then res.covered.enfile = true end
    end

    -- The limits lift, and the leftover live Neovim is gone
    if S.fd_limit and S.now_ns < S.fd_limit.until_ns then
      S.now_ns = S.fd_limit.until_ns
      table.insert(S.trace, 'the limit lifts')
    end
    if planted and planted.kind == 'live' then S.alive[LIVE_PID] = nil end
    for _, name in ipairs({ 'one', 'two' }) do
      alone(name, stores[name], function() check.check_gets(S, ctx, name, stores[name]) end)
    end
    raise_failure()

    -- The files hold exactly the adds that returned success, and every
    -- snapshot snapshots.put returned
    local want_list = check.check_acked(S, ctx)
    local acked = {}
    for _, body in ipairs(ctx.acked) do acked[body] = true end
    for _, c in ipairs(want_list) do
      if not acked[c.body] then error('the files hold "' .. c.body .. '", which no add returned success for', 0) end
    end
    for sha in pairs(ctx.puts) do
      if not data_of(S, LOC.snapshots .. '/' .. sha) then error('snapshots.put returned ' .. sha .. ', but it has no file', 0) end
    end
    local want = vim.inspect(want_list)
    local function synced()
      sync.sync_data()
      return vim.inspect(journal.comments())
    end
    for _, name in ipairs({ 'one', 'two' }) do
      local got = alone(name, stores[name], synced)
      if got ~= want then error(name .. ' after a sync holds ' .. got .. '\nthe files hold ' .. want, 0) end
    end
    raise_failure()
    for path in pairs(S.dirs) do
      if path:match(PRIVATE .. '$') then error('a private lock folder is left: ' .. path, 0) end
    end
    if S.locks[S.paths[LOC.flock]] ~= nil then error('the flock is left held', 0) end
  end)
  snapshots.put, vim.notify = orig_put, orig_notify
  untrack()
  config.options.segment_max_bytes = saved_max
  S.on_step, S.only = nil, nil
  if not ok then res.err = err end
  return res
end

local listing = check.listing

-- Property. After a store's opens fail at a descriptor limit (EMFILE for
-- one Neovim, ENFILE for the machine) for up to 3 s, from a seeded call of
-- a seeded kind of open, and the limits lift, the files hold exactly the
-- adds that returned success and every snapshot put returned, no lock of a
-- running Neovim was broken meanwhile, an unreadable lock's holder is
-- never taken over, and a lock left naming a store comes with the error of
-- its unreadable pid file. A failed open changes nothing (test/sim_fs.lua
-- S.limit_fds, Rules L1-L2).
assert.run_test('property: fd exhaustion: after opens fail at a descriptor limit, no comment is lost or invented and no running Neovim\'s lock is broken', function()
  local traces, seen = {}, {}
  gen.check('fd exhaustion', function(seed)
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

assert.run_test('fd exhaustion: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed).trace), listing(run(seed).trace), 'seed ' .. seed)
  end
end)

assert.run_test('fd exhaustion: a failure gives its seed, the steps that ran with the failed opens among them, and the assertion', function()
  local seed
  for s = 1, 50 do
    if listing(run(s).trace):find('-> E[MN]FILE') then
      seed = s
      break
    end
  end
  assert.truthy(seed, 'some seed fails an open')
  local saved, trace = vim.env.QFR_SEED, nil
  vim.env.QFR_SEED = tostring(seed)
  local ok, err = pcall(gen.check, 'fd exhaustion', function(s)
    trace = run(s).trace
    error('forced', 0)
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = string.format('fd exhaustion: failed on seed %d (QFR_SEED=%d replays it)\n', seed, seed)
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(run(seed).trace), 1, true), 'lists the steps that ran')
  assert.truthy(err:find('-> E[MN]FILE'), 'the failed opens among them')
  assert.equals(err:sub(-#'forced'), 'forced', 'ends with the assertion')
end)

test_helper.cleanup_test_environment()

return assert
