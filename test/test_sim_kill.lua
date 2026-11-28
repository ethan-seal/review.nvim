-- Neovims killed on the simulated fs (test/sim_fs.lua): a production store
-- ended at the fs call it is parked on, as the kernel ends a killed
-- process, with no cleanup of its own; then the review the other Neovims
-- open, and its lock, checked over seeded runs.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated process kill tests...')

test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local config = require('review.config')
local file = require('review.file')
local journal = require('review.store.journal')
local lock = require('review.store.lock')
local log = require('review.log')
local segment = require('review.store.segment')
local location = require('review.store.location')
local store = require('review.store')
local sync = require('review.store.sync')

local LOC = sim_fs.LOC
local EVENTS = LOC.events
local PID_FILE = LOC.lock .. '/pid'
local LOCK_EX_NB = 6

-- The temp of the segment a store of pid `pid` creates: in the review's
-- local/tmp, never beside the events dir
local function seg_tmp(pid) return LOC.tmp .. '/events.tmp.' .. pid end
-- The marker files an in-repo review gets on first use, and what each holds
local GITIGNORE, GITATTRIBUTES = LOC.dir .. '/local/.gitignore', EVENTS .. '/.gitattributes'
local MARKERS = { [GITIGNORE] = '*\n', [GITATTRIBUTES] = '*.jsonl merge=union\n' }
-- The marker a write to `path` is to the temp of, for a store of pid `pid`
local function marker_of_temp(path, pid)
  for marker in pairs(MARKERS) do
    if path == LOC.tmp .. '/' .. vim.fn.fnamemodify(marker, ':t') .. '.tmp.' .. pid then return marker end
  end
end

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
  S.mkdirs(sim_fs.ROOT)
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
  local seg1, tmp = segment.path(EVENTS, 1), seg_tmp(1001)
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
  local seg1, tmp = segment.path(EVENTS, 1), seg_tmp(1001)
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

---------------------------------------------------------------------------
-- The property: killed store

local STEPS, MAX_BYTES = 10, 700
-- store/lock.lua's STALE_SECONDS and WAIT_MS: today's behaviour, which the
-- lock property expects
local STALE_SECONDS, WAIT_NS = 10, 1000 * 1e6
local TIMED_OUT = 'Timed out waiting for the lock ' .. LOC.lock
-- The two stores' pids: one's pid file torn after "100" names two
local PIDS = { one = 1001, two = 100 }
local C_PID = 1003
-- A Neovim dead before the run, whose lock some runs start with
local EARLIER_PID = 999
-- Where a kill is aimed: the first fs call of that kind (see kinds_of) the
-- victim parks at once it has parked at `after` calls; 'any': that call
local TARGETS = { 'pid_open', 'pid_write', 'pid_write', 'locked', 'append', 'temp_write', 'marker_write', 'linked',
  'seal', 'break', 'any', 'any' }
-- What the default seeds must cover: kills landing in each kind (locked:
-- leaving a lock directory the next lock attempt alone finds; pid_write_live:
-- a pid file torn to a prefix naming a live store; marker_missing: a marker
-- temp torn before any change made the marker), C and a third store on
-- the dead pid, a store on it writing a torn temp anew (a segment's, a
-- marker's), a store that timed C out taking the lock, or dying, and a
-- clock step inside a lock attempt
local COVERAGE = { 'pid_open', 'pid_write_live', 'locked', 'append', 'temp_write', 'marker_write', 'marker_missing',
  'linked', 'seal', 'break', 'reuse_C', 'reuse_D', 'temp_rewritten', 'marker_rewritten', 'blocker_takes',
  'blocker_dies', 'step_in_attempt' }

-- The kinds of the pending fs call `call` of the actor `name`, whose pid is
-- `pid`: pid_open (opening the lock's pid file: between the lock's mkdir
-- and the pid write), pid_write, append (a write to a segment), temp_write
-- (to its new segment's temp), marker_write (to the temp of a marker file),
-- linked (removing its temp, already linked to
-- a segment), locked (in the locked function: both locks held), seal (in
-- the creation of segment 2 or later), break (moving a stale lock aside,
-- or removing it there)
local function kinds_of(S, ctx, name, pid, call)
  local k = {}
  if not call then return k end
  local path = path_of(S, call)
  local tmp = seg_tmp(pid)
  if call.op == 'open' and path == PID_FILE and call.flags == 'w' then k.pid_open = true end
  if call.op == 'write' then
    if path == PID_FILE then k.pid_write = true end
    if path == tmp then k.temp_write = true end
    if path and marker_of_temp(path, pid) then k.marker_write = true end
    if path and path:match('^' .. vim.pesc(EVENTS) .. '/%d+%.jsonl$') then k.append = true end
  end
  if call.op == 'unlink' and path == tmp and S.paths[tmp] then
    for p, ino in pairs(S.paths) do
      if p ~= tmp and ino == S.paths[tmp] then k.linked = true end
    end
  end
  if ctx.in_fn[name] then k.locked = true end
  if (ctx.creating[name] or 0) >= 2 then k.seal = true end
  local aside = LOC.lock .. '.stale-'
  if (call.op == 'rename' and call.from == LOC.lock) or (path and path:sub(1, #aside) == aside) then
    k['break'] = true
  end
  return k
end

-- The comments gen.oracle folds from the simulated journal's segments, as
-- they are now (written to a scratch dir)
local function oracle(S)
  local dir = vim.fn.tempname() .. '-killed'
  vim.fn.mkdir(dir, 'p')
  for _, n in ipairs(segment.list(EVENTS, S.fs)) do
    local fh = io.open(segment.path(dir, n), 'wb')
    fh:write(data_of(S, segment.path(EVENTS, n)))
    fh:close()
  end
  local got = gen.oracle(dir)
  vim.fn.delete(dir, 'rf')
  return got
end

-- The append the kill cut short (inflight: its lines, and, killed at its
-- write, the inode written, where and what): of its events, those in the
-- final files are a prefix, each whole (a complete line with its eid is its
-- line); a torn rest stays after the last \n of its bytes, or a later
-- append starts with \n.
local function check_inflight(S, inflight)
  local by_eid, found = {}, {}
  for i, line in ipairs(inflight.lines) do by_eid[vim.json.decode(line).eid] = i end
  for _, n in ipairs(segment.list(EVENTS, S.fs)) do
    for line in data_of(S, segment.path(EVENTS, n)):gmatch('([^\n]*)\n') do
      local ok, ev = pcall(vim.json.decode, line)
      local i = ok and type(ev) == 'table' and by_eid[ev.eid]
      if i then
        if line ~= inflight.lines[i] then
          error(string.format('in-flight event %d is logged, not whole: %s', i, line), 0)
        end
        if found[i] then error(string.format('in-flight event %d is logged twice', i), 0) end
        found[i] = true
      end
    end
  end
  local k = 0
  while found[k + 1] do k = k + 1 end
  for i in pairs(found) do
    if i > k then error(string.format('in-flight events present: %s, not a prefix', vim.inspect(found)), 0) end
  end
  local w = inflight.write
  if not w or w.n == 0 then return end
  local data = S.files[w.ino].data
  if data:sub(w.at + 1, w.at + w.n) ~= w.data:sub(1, w.n) then error('the bytes that landed were changed', 0) end
  local rest = data:sub(w.at + w.n + 1)
  if w.data:sub(w.n, w.n) ~= '\n' and rest ~= '' and rest:sub(1, 1) ~= '\n' then
    error('a later append runs on from the torn line: ' .. rest:sub(1, 40), 0)
  end
end

-- One run of `seed`: two stores take seeded adds and syncs (segments sealed
-- at MAX_BYTES), and one, the victim, is killed at a seeded point (or once
-- done); the survivor, and in some runs a third store on the dead pid
-- (adding, or only syncing), finish. Then store C (on the dead pid in some
-- runs) opens the review and adds until it has taken the lock, and the
-- review is checked.
-- Returns { trace, err, covered (the COVERAGE keys the run covered) }
local function run(seed)
  local plan = gen.rng(seed * 19 + 2)
  local S = sim_fs.new(gen.rng(seed * 19 + 1))
  S.plan_clock(gen.rng(seed * 19 + 11))
  local clock = gen.rng(seed * 19 + 12)
  local res = { trace = S.trace, covered = {}, stepped = S.stepped }
  local victim = plan:int(1, 2) == 1 and 'one' or 'two'
  local survivor = victim == 'one' and 'two' or 'one'
  local target = plan:pick(TARGETS)
  local after = target == 'break' and 0 or plan:int(0, 150)
  -- Half the marker kills come before any marker is made
  if target == 'marker_write' and plan:int(1, 2) == 1 then after = 0 end
  local reuse = plan:pick({ 'none', 'C', 'D', 'D syncing only' })
  local dead = PIDS[victim]
  table.insert(S.trace, string.format('plan: kill %s at %s after %d calls; on its pid: %s', victim, target, after,
    reuse == 'none' and 'no store' or reuse))
  S.mkdirs(sim_fs.ROOT)
  if target == 'break' or plan:int(1, 4) == 1 then
    S.mkdirs(LOC.lock)
    S.bind(PID_FILE, EARLIER_PID .. '\n')
    table.insert(S.trace, 'the lock an earlier Neovim, pid ' .. EARLIER_PID .. ', left')
  end
  local stores = {
    one = S.new_store(gen.rng(seed * 19 + 3), PIDS.one),
    two = S.new_store(gen.rng(seed * 19 + 4), PIDS.two),
  }
  -- by_pid: the store names by pid; inside: the actors in lock.with_lock;
  -- in_fn: in its locked function; creating: the segment each creates;
  -- appending: the lines each appends; acked: the bodies of the adds that
  -- returned success; lock_done: an attempt alone after the kill succeeded
  local ctx = { by_pid = { [PIDS.one] = 'one', [PIDS.two] = 'two' }, inside = {}, in_fn = {}, creating = {},
    appending = {}, acked = {}, killed = false, lock_done = false }

  local function add(name, body)
    table.insert(S.trace, name .. ' add ' .. body)
    if store.add({ filename = abs, lnum = 1, kind = 'note', body = body }) then
      table.insert(ctx.acked, body)
      table.insert(S.trace, name .. ' added ' .. body)
    end
  end
  local function steps(name, my, syncs_only)
    for i = 1, STEPS do
      if my:int(1, 3) == 1 or syncs_only then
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

  local function others_inside(me)
    for name in pairs(ctx.inside) do
      if name ~= me and not S.actors[name].killed then return true end
    end
    return false
  end
  -- What a taker `st` meets: no lock directory, or one naming no pid (a
  -- missing or empty pid file, or one torn before any digit), the taker's
  -- pid, a live store's or a dead one (its leading digits)
  local function lock_state(st)
    local d = S.dirs[LOC.lock]
    if not d then return { kind = 'free' } end
    local data = data_of(S, PID_FILE)
    local p = data and tonumber(data:match('^%d+'))
    if not p then return { kind = 'no pid', mtime = d.mtime.sec } end
    if p == st.services.pid() then return { kind = 'own pid', pid = p } end
    return { kind = S.alive[p] and 'live pid' or 'dead pid', pid = p }
  end
  -- A no-pid lock's age in the wall clock now: the one reader's seconds
  -- less the directory's mtime
  local function lock_age(before) return (S.wall()) - before.mtime end
  -- Record that lock's age from now to the call of the returned function:
  -- now, at every scheduler pick, either side of every clock step. Returns
  -- the ages (appended to as the run goes) and the function, which records
  -- the last one and stops watching.
  local function watch_ages(before)
    local ages = { lock_age(before) }
    local on_step, step = S.on_step, S.step
    local function note() table.insert(ages, lock_age(before)) end
    S.on_step = function()
      note()
      if on_step then on_step() end
    end
    S.step = function(ms)
      res.covered.step_in_attempt = true
      note()
      step(ms)
      note()
    end
    return ages, function()
      note()
      S.on_step, S.step = on_step, step
    end
  end
  -- A lock attempt made alone after the kill, against today's behaviour
  -- (store/lock.lua stale, docs/journal.md): it succeeds within its
  -- deadline, but times out on a lock naming a live store other than the
  -- taker (a reused pid, or a torn pid file naming one), and on one naming
  -- no pid while its age is within STALE_SECONDS either way at every pick
  -- of the attempt, a step inside it included. It succeeds on one whose age
  -- is beyond at every pick, and either happens otherwise: a step out and
  -- back between two of the store's age checks goes unseen (Rule C2,
  -- test/sim_fs.lua).
  local function check_attempt(me, before, t0, r, ages)
    if not r[1] then return end
    local t1 = S.now_ns
    local ok, err = r[2] == true, r[2] ~= true and r[3] or nil
    local timed_out = not ok and err == TIMED_OUT
    local why
    if before.kind == 'live pid' then
      if not timed_out then why = 'expected ' .. TIMED_OUT end
      ctx.blocker = ctx.by_pid[before.pid]
    elseif before.kind == 'no pid' then
      local within, beyond = true, true
      for _, age in ipairs(ages) do
        if math.abs(age) <= STALE_SECONDS then beyond = false else within = false end
      end
      if within then
        if not timed_out then
          why = 'expected ' .. TIMED_OUT .. ', the directory within ' .. STALE_SECONDS .. ' s of now throughout'
        elseif t1 - t0 <= WAIT_NS then
          why = 'timed out before its deadline'
        end
      elseif beyond and not ok then
        why = 'expected success, the directory more than ' .. STALE_SECONDS .. ' s from now throughout'
      elseif not ok and not timed_out then
        why = 'expected success or ' .. TIMED_OUT
      end
    elseif not ok then
      why = 'expected success'
    elseif t1 - t0 > WAIT_NS then
      why = 'succeeded after its deadline'
    end
    if ctx.killed_locked and before.pid == dead then res.covered.locked = true end
    local line = string.format('%s lock attempt alone after the kill: %s%s -> %s (%.3f s)', me, before.kind,
      before.pid and (' ' .. before.pid) or '', ok and 'ok' or tostring(err), (t1 - t0) / 1e9)
    table.insert(S.trace, line)
    if why then error(line .. ': ' .. why, 0) end
    if ok then ctx.lock_done = true end
  end

  -- Instruments: the lock attempts, the locked functions, the segments
  -- created and the appends
  local orig = { with_lock = lock.with_lock, create = segment.create, append = log.append,
    seed_markers = location.seed_markers }
  -- A store on the dead pid seeding markers rewrites the temps of its name
  location.seed_markers = function(loc, fs)
    local me = S.actor
    if ctx.killed and me and me ~= victim and stores[me] and stores[me].services.pid() == dead then
      ctx.seeded_dead = true
    end
    return orig.seed_markers(loc, fs)
  end
  lock.with_lock = function(loc, fn, st, fs)
    local me = S.actor
    if not me or ctx.inside[me] then return orig.with_lock(loc, fn, st, fs) end
    local checked = ctx.killed and not ctx.lock_done and (me == survivor or me == 'C')
    local before, t0, ages, stop
    if checked then
      -- Alone: once no other live actor is in the lock, with no other
      -- resumed until it returns
      while others_inside(me) do S.spin() end
      S.only = me
      before, t0 = lock_state(st), S.now_ns
      if before.kind == 'no pid' then
        ages, stop = watch_ages(before)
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
      check_attempt(me, before, t0, r, ages)
    end
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end
  segment.create = function(dir, n, ...)
    local me = S.actor
    if me then ctx.creating[me] = n end
    local r = vim.F.pack_len(orig.create(dir, n, ...))
    if me then ctx.creating[me] = nil end
    -- A store on the dead pid removes the torn temp of its name and writes
    -- it anew
    if ctx.torn and me and me ~= victim and stores[me] and stores[me].services.pid() == dead then
      if r[1] == nil then
        error(string.format('%s, on the dead pid, could not create segment %d: %s', me, n, tostring(r[2])), 0)
      end
      if S.paths[ctx.torn.tmp] == ctx.torn.ino then error('the torn temp is still there', 0) end
      res.covered.temp_rewritten = true
    end
    return unpack(r, 1, r.n)
  end
  log.append = function(path, events, ...)
    local me = S.actor
    if me then
      -- As log.append encodes them: the same tables, unchanged since
      local lines = {}
      for i, ev in ipairs(events) do lines[i] = vim.json.encode(ev) end
      ctx.appending[me] = lines
    end
    local r = vim.F.pack_len(orig.append(path, events, ...))
    if me then ctx.appending[me] = nil end
    return unpack(r, 1, r.n)
  end

  -- The kill: at the first call of the target kind once `after` calls are
  -- made, or once the victim is done
  local third
  S.on_step = function()
    local a = S.actors[victim]
    if ctx.killed or not a then return end
    local call = S.pending[victim]
    local k = kinds_of(S, ctx, victim, dead, call)
    local done = coroutine.status(a.co) == 'dead'
    if not done and not ((S.calls[victim] or 0) >= after and (target == 'any' or k[target])) then return end
    local inflight = ctx.appending[victim] and { lines = ctx.appending[victim] }
    if inflight and k.append then
      local ino = S.handles[call.fd].ino
      inflight.write = { ino = ino, at = #S.files[ino].data, data = call.data }
    end
    if k.temp_write then
      ctx.torn = { tmp = path_of(S, call), ino = S.handles[call.fd].ino, n = ctx.creating[victim] }
    end
    local marker = k.marker_write and marker_of_temp(path_of(S, call), dead)
    local marker_ino = marker and S.paths[marker]
    if marker then
      ctx.torn_marker = { marker = marker, tmp = path_of(S, call), ino = S.handles[call.fd].ino }
      if not marker_ino then res.covered.marker_missing = true end
    end
    S.kill(victim)
    -- A kill mid-write of a marker's temp leaves the marker as it was: there
    -- only if an earlier change made it
    if marker and S.paths[marker] ~= marker_ino then
      error('the kill mid-write of the temp of ' .. marker .. ' changed the marker', 0)
    end
    ctx.killed, ctx.inflight, ctx.killed_locked = true, inflight, k.locked
    if inflight and inflight.write then inflight.write.n = #S.files[inflight.write.ino].data - inflight.write.at end
    if third then
      third.store = S.new_store(gen.rng(seed * 19 + 5), dead)
      stores.three, ctx.by_pid[dead] = third.store, 'three'
      res.covered.reuse_D = true
    end
    for _, kind in ipairs({ 'pid_open', 'append', 'temp_write', 'marker_write', 'linked', 'seal', 'break' }) do
      if k[kind] then res.covered[kind] = true end
    end
    local torn_pid = k.pid_write and tonumber((data_of(S, PID_FILE) or ''):match('^%d+'))
    if torn_pid and S.alive[torn_pid] then res.covered.pid_write_live = true end
  end

  local saved_max, notify = config.options.segment_max_bytes, vim.notify
  config.options.segment_max_bytes = MAX_BYTES
  -- Timed-out adds and torn lines are notified: not this test's output
  vim.notify = function() end
  local ok, err = pcall(function()
    local actors = {
      { name = 'one', store = stores.one, co = coroutine.create(function() steps('one', gen.rng(seed * 19 + 6)) end) },
      { name = 'two', store = stores.two, co = coroutine.create(function() steps('two', gen.rng(seed * 19 + 7)) end) },
    }
    if reuse:sub(1, 1) == 'D' then
      -- A third store, given the dead pid once the victim is killed
      third = { name = 'three', co = coroutine.create(function()
        while not ctx.killed do S.spin() end
        steps('three', gen.rng(seed * 19 + 8), reuse ~= 'D')
      end) }
      table.insert(actors, third)
    end
    S.run(actors)
    S.on_step = nil
    if not ctx.killed then error('the victim was never killed', 0) end

    -- C adds until a lock attempt alone after the kill has succeeded; a
    -- store a timed-out attempt met then takes the lock or dies
    local c_pid = reuse == 'C' and dead or C_PID
    if reuse == 'C' then res.covered.reuse_C = true end
    stores.C = S.new_store(gen.rng(seed * 19 + 9), c_pid)
    ctx.by_pid[c_pid] = 'C'
    local cr = gen.rng(seed * 19 + 10)
    alone('C', stores.C, store.all)
    ctx.blocker = nil
    local adds, tries = cr:int(1, 4), 0
    while adds > 0 or not ctx.lock_done do
      tries = tries + 1
      if tries > 30 then error('C never took the lock', 0) end
      local b = ctx.blocker
      ctx.blocker = nil
      if b and cr:int(1, 2) == 1 then
        S.kill(b)
        res.covered.blocker_dies = true
      elseif b then
        alone(b, stores[b], function() add(b, b .. ' takes ' .. cr:hex(8)) end)
        res.covered.blocker_takes = true
      end
      alone('C', stores.C, function() add('C', string.format('C %d %s', tries, cr:hex(cr:int(8, 40)))) end)
      adds = adds - 1
    end

    -- The review: the oracle's comments, holding every add that returned
    -- success, are C's and the survivor's after a sync
    local want_list = oracle(S)
    local bodies = {}
    for _, c in ipairs(want_list) do bodies[c.body] = true end
    for _, body in ipairs(ctx.acked) do
      if not bodies[body] then
        error('the add of "' .. body .. '" returned success, but the files do not hold it', 0)
      end
    end
    local want = vim.inspect(want_list)
    local function synced() sync.sync_data() return vim.inspect(journal.comments()) end
    local got = alone('C', stores.C, synced)
    if got ~= want then error('C holds ' .. got .. '\nthe files hold ' .. want, 0) end
    if not S.actors[survivor].killed then
      got = alone(survivor, stores[survivor], synced)
      if got ~= want then error(survivor .. ' after a sync holds ' .. got .. '\nthe files hold ' .. want, 0) end
    end
    if ctx.inflight then check_inflight(S, ctx.inflight) end
    -- A torn temp never reaches its name: its segment is absent or another's
    if ctx.torn and S.paths[segment.path(EVENTS, ctx.torn.n)] == ctx.torn.ino then
      error('the torn temp of segment ' .. ctx.torn.n .. ' reached its name', 0)
    end
    -- Every temp is under local/tmp, and both markers are whole: the next
    -- change made them
    for path in pairs(S.paths) do
      if path:find('.tmp.', 1, true) and path:sub(1, #LOC.tmp + 1) ~= LOC.tmp .. '/' then
        error('a temp outside local/tmp: ' .. path, 0)
      end
    end
    for marker, want in pairs(MARKERS) do
      if data_of(S, marker) ~= want then
        error(string.format('%s holds %s, not %s', marker, vim.inspect(data_of(S, marker)), vim.inspect(want)), 0)
      end
    end
    -- A torn marker temp never reaches its name, and stays in local/tmp
    -- unless a store given the dead pid wrote its own
    local tm = ctx.torn_marker
    if tm then
      if S.paths[tm.marker] == tm.ino then error('the torn temp of ' .. tm.marker .. ' reached its name', 0) end
      local stays = S.paths[tm.tmp] == tm.ino
      if ctx.seeded_dead then
        if stays then error('a store on the dead pid left its torn temp ' .. tm.tmp, 0) end
        res.covered.marker_rewritten = true
      elseif not stays then
        error('the dead pid\'s torn temp ' .. tm.tmp .. ' did not stay', 0)
      end
    end
  end)
  lock.with_lock, segment.create, log.append = orig.with_lock, orig.create, orig.append
  location.seed_markers = orig.seed_markers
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

-- Property. After a Neovim is killed at any fs call of a seeded run, with
-- no cleanup, the review the others open holds what the files hold
-- (gen.oracle, never the production reducer), including every add that
-- returned success; of the killed store's append, a prefix of whole events;
-- and the first lock attempt made alone after the kill behaves as today's
-- lock does (check_attempt). The simulator kills as a real kernel would
-- (test/sim_fs.lua S.kill: torn at a write only, the clocks the stores read).
assert.run_test('property: killed store: after a Neovim is killed at any step, the others open a review holding every acknowledged add, and take the lock back', function()
  local traces, seen, steps = {}, {}, {}
  gen.check('killed store', function(seed)
    local res = run(seed)
    traces[seed] = res.trace
    vim.list_extend(steps, res.stepped)
    if res.err then error(res.err, 0) end
    for k in pairs(res.covered) do seen[k] = (seen[k] or 0) + 1 end
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
  if (vim.env.QFR_SEED or '') == '' then
    for _, k in ipairs(COVERAGE) do
      assert.truthy((seen[k] or 0) > 0, 'some run covered ' .. k .. ': ' .. vim.inspect(seen))
    end
    local missing = sim_fs.missing_steps(steps)
    assert.equals(0, #missing, 'the seeds\' clock steps never were: ' .. table.concat(missing, ', '))
  end
end)

assert.run_test('killed store: the same seed gives the same trace', function()
  for _, seed in ipairs({ 1, 9 }) do
    assert.equals(listing(run(seed).trace), listing(run(seed).trace), 'seed ' .. seed)
  end
end)

assert.run_test('killed store: a failure gives its seed, the steps that ran with the kill among them, and the assertion', function()
  local saved = vim.env.QFR_SEED
  vim.env.QFR_SEED = nil
  local trace
  local ok, err = pcall(gen.check, 'killed store', function(seed)
    trace = run(seed).trace
    if seed == 4 then error('forced on four', 0) end
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = 'killed store: failed on seed 4 (QFR_SEED=4 replays it)\n'
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(run(4).trace), 1, true), 'lists the steps that ran')
  assert.truthy(err:find('%d+%. kill ' .. (run(4).trace[1]:match('^plan: kill (%a+)'))), 'the kill among them')
  assert.equals(err:sub(-#'forced on four'), 'forced on four', 'ends with the assertion')
end)

assert.run_test('killed store: a failure lists the clock steps among the steps that ran', function()
  local seed
  for s = 1, 50 do
    if listing(run(s).trace):find('clock step', 1, true) then
      seed = s
      break
    end
  end
  assert.truthy(seed, 'some seed steps the clock')
  local saved, trace = vim.env.QFR_SEED, nil
  vim.env.QFR_SEED = tostring(seed)
  local ok, err = pcall(gen.check, 'killed store', function(s)
    trace = run(s).trace
    error('forced', 0)
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = string.format('killed store: failed on seed %d (QFR_SEED=%d replays it)\n', seed, seed)
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find('clock step', 1, true), 'the clock step among the steps')
  assert.equals(err:sub(-#'forced'), 'forced', 'ends with the assertion')
end)

---------------------------------------------------------------------------
-- A step of the wall clock against the lock, by example

-- A lock directory with no pid, left by a killed store, `age` s old when
-- the wall clock steps by each of `steps` (ms); `holder`, a pid of a live
-- store, names the lock instead. Then a store takes the lock alone, with
-- `during` (optional: { picks, ms }) a step that many picks into the
-- attempt. Returns S, the attempt's ok and error, and how long it ran on
-- the monotonic clock (ns)
local function take_after(age, steps, holder, during)
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(sim_fs.ROOT)
  S.mkdirs(LOC.lock)
  if holder then
    S.bind(PID_FILE, holder .. '\n')
    S.new_store(gen.rng(3), holder)
  end
  S.now_ns = S.now_ns + age * 1e9
  for _, ms in ipairs(steps) do S.step(ms) end
  if during then S.step_in(during[1], during[2]) end
  local st = S.new_store(gen.rng(2), 1002)
  local t0, r = S.now_ns, nil
  S.run({ { name = 'taker', store = st, co = coroutine.create(function()
    r = vim.F.pack_len(lock.with_lock(LOC, function() return true end, st, S.fs))
  end) } })
  return S, r[1], r[2], S.now_ns - t0
end

assert.run_test('sim clock step: a lock with no pid 5 s old and a 10 s step forward: the taker breaks it at once, where it would time out without the step', function()
  local _, ok, _, took = take_after(5, { 10000 })
  assert.truthy(ok, 'the taker took the lock')
  assert.truthy(took < WAIT_NS / 10, 'at once, not after the wait')
  local _, ok2, err2, took2 = take_after(5, {})
  assert.falsy(ok2, 'without the step it does not')
  assert.equals(err2, TIMED_OUT, 'it times out')
  assert.truthy(took2 > WAIT_NS, 'after its deadline')
end)

assert.run_test('sim clock step: a lock with no pid 12 s old and a 5 s step back: the taker times out, where it would break it without the step', function()
  local _, ok, err = take_after(12, { -5000 })
  assert.falsy(ok, 'the taker did not take the lock')
  assert.equals(err, TIMED_OUT, 'it times out')
  local _, ok2, _, took2 = take_after(12, {})
  assert.truthy(ok2, 'without the step it breaks it')
  assert.truthy(took2 < WAIT_NS / 10, 'at once')
end)

assert.run_test('sim clock step: a lock with no pid 5 s old and an hour\'s step back: the taker breaks it at once', function()
  local _, ok, _, took = take_after(5, { -3600000 })
  assert.truthy(ok, 'the taker took the lock')
  assert.truthy(took < WAIT_NS / 10, 'at once, not after the wait')
end)

assert.run_test('sim clock step: a step back of an hour inside a lock wait: the deadline is the monotonic clock\'s, one second', function()
  local S, ok, err, took = take_after(0, {}, 1001, { 30, -3600000 })
  assert.equals(#S.stepped, 1, 'the step was taken')
  assert.truthy(S.stepped[1].waiting, 'inside a wait')
  assert.falsy(ok, 'the lock a live store holds is not taken')
  assert.equals(err, TIMED_OUT, 'it times out')
  assert.truthy(took > WAIT_NS and took < WAIT_NS * 1.1, 'at its deadline: ' .. took / 1e9 .. ' s')
end)

test_helper.cleanup_test_environment()

return assert
