-- A seeded simulated filesystem under a scheduler of coroutines: every fs
-- call (file.disk's names and returns) yields to the scheduler first, when
-- made by an actor, so a seed decides how the actors' calls interleave.
--
-- State: files by inode ({ ino, data, mtime, ctime, mode }), the inode each
-- file path is bound to, the directories by path ({ ino, mtime, ctime }),
-- the open handles (fd -> { ino, path, dir, append, owner: the actor that
-- opened it }), the flocks (ino -> the fd holding it), the clocks (now_ns,
-- the monotonic one; offset_ns, how far the wall clock is from it) and the
-- process table (alive: pid -> true).
-- - Open handles: fstat, read and write go through the handle's inode, never
--   the path, so a handle keeps the file it opened across a rename or a
--   replacement (S.bind).
-- - flock (flock(2)): one exclusive lock per file, owned by an open file
--   description: every open makes a new one, even of a file already open.
--   LOCK_EX|LOCK_NB from another description fails with EWOULDBLOCK (the
--   errno lock.lua takes for contention); LOCK_UN, or closing the fd,
--   releases it.
-- - Directories: mkdir of an existing path fails EEXIST; rmdir removes only
--   an empty directory; rename moves a directory with its entries.
-- - Paths: a call on a path below a file fails ENOTDIR, as the kernel does
--   (open(2)); below a missing directory, ENOENT.
-- - Times: two clocks, as on a machine. The monotonic one, S.now_ns, runs
--   the stores' hrtime and their waits and deadlines; the wall one, S.wall,
--   is it plus the offset S.step moves and the 1700000000 s epoch, and
--   runs the stores' time and gettimeofday and stamps every time as a
--   kernel would: a new entry's mtime and ctime; its parent directory's
--   on each create or remove in it (a rename is both); a file's on write
--   and truncation; an inode's ctime on link, unlink and rename.
--   Each fs call that stamps advances the monotonic clock 1 µs (tick), and
--   the scheduler advances it past idle time (S.run); a store's wait only
--   puts its actor asleep until the monotonic clock has moved by what it
--   waits.
-- - Processes: a store's pid is alive from S.new_store until S.kill kills
--   its actor; any other pid is dead. S.freeze stops an actor for a time
--   with its pid alive; S.suspend steps the wall clock alone.
-- - Stores (S.new_store): production stores (store/state.lua) on the
--   review M.LOC (the in-repo review of the repo M.ROOT), every service of
--   theirs the simulation's.
-- - Durable state: beside what processes see, the disk keeps what a power
--   cut would leave (S.durable, cut by S.power_loss).
-- - Descriptor limits: S.limit_fds makes an actor's opens fail EMFILE, or
--   every actor's ENFILE, for a time (Rules L1-L2 there).
-- - A failing seed: a seed that breaks a property on today's code is a
--   plugin bug until shown otherwise. No check is weakened to make it
--   pass, nor any Rule of the clocks (C1-C2), the kill (1-2), the power
--   cut (P1-P2) or the descriptor limit (L1-L2): the work stops as blocked
--   with the seed and the steps that ran, and the plugin's fix is filed first.
local M = {}

local state = require('review.store.state')

-- The review the simulated stores work on, laid out as an in-repo review
-- (the default for a Git toplevel): M.ROOT is the repo, the only directory
-- a run starts with made; the plugin creates the review's directories and
-- markers itself
M.ROOT = '/sim/repo'
M.LOC = require('review.store.location').repo_location(M.ROOT .. '/.review')

local LOCK_EX_NB, LOCK_UN = 6, 8
-- EWOULDBLOCK (EAGAIN on Linux, 11; 35 on macOS and the BSDs), as lock.lua
-- reads it
local has_ffi, ffi = pcall(require, 'ffi')
M.EAGAIN = (has_ffi and ffi.os == 'Linux') and 11 or 35

local function parent(path) return path:match('^(.*)/[^/]+$') end
local function name(path) return vim.fs.basename(path) end

-- What a set of runs' steps (S.stepped, concatenated) must cover: steps
-- both ways, one inside a lock wait (an actor asleep), one between a write
-- and its sync (an actor parked at its fsync) and one an hour back.
-- Returns the names of what they do not
function M.missing_steps(steps)
  local seen = {}
  for _, s in ipairs(steps) do
    seen[s.ms > 0 and 'forward' or 'back'] = true
    if s.waiting then seen['inside a lock wait'] = true end
    if s.syncing then seen['between a write and a sync'] = true end
    if s.ms <= -3600000 then seen['an hour back'] = true end
  end
  local missing = {}
  for _, k in ipairs({ 'forward', 'back', 'inside a lock wait', 'between a write and a sync', 'an hour back' }) do
    if not seen[k] then table.insert(missing, k) end
  end
  return missing
end

-- A new simulation drawing from `rng` (gen_journal's PRNG)
function M.new(rng)
  local S = { files = {}, paths = {}, dirs = { [''] = true, ['/'] = true }, handles = {}, locks = {}, trace = {},
    now_ns = 0, offset_ns = 0, next_ino = 1, next_fd = 3, actor = nil, flock_failed = {}, contended = 0,
    alive = {}, pending = {}, calls = {}, actors = {}, activity = 0, picks = 0, clock_plan = {}, stepped = {},
    all_dirs = {}, durable = { files = {}, dirs = { [0] = { entries = {}, saved = {}, log = {} } } },
    fd_failures = {} }

  -- The simulated clocks.
  --
  -- Property. A simulated run sees the clocks a machine gives, but one
  -- repeated stamp: the wall clock jumps, the monotonic one does not.
  -- - Rule C1, one reader per clock. Every simulated wall-clock read
  --   (the stamps, time, gettimeofday) goes through
  --   S.wall, which adds the offset; hrtime, wake times and the checks'
  --   own elapsed times and orderings (S.now_ns) read the monotonic clock
  --   alone. No store deadline reads the wall clock, so a step never fires
  --   one early or late.
  -- - Rule C2, no stamp twice. The reader (store/reader.lua) assumes a
  --   rewrite changes size, inode or ctime; a step back could hand a
  --   same-size rewrite an earlier ctime, so tick never hands out a stamp
  --   twice, but moves on to the next unused nanosecond. Not covered: a
  --   stamp handed out twice (a step back onto an earlier stamp, or coarse
  --   kernel timestamps), with which a same-size, same-inode rewrite can
  --   keep its stat identity, which the reader does not detect either.
  local EPOCH = 1700000000
  local function wall_ns() return S.now_ns + S.offset_ns end
  local function split(w) return EPOCH + math.floor(w / 1e9), w % 1e9 end
  -- The wall clock now, as seconds and nanoseconds
  function S.wall() return split(wall_ns()) end

  -- The wall clock steps by `ms` (negative: back), recorded in the trace.
  -- Only between two scheduler picks, or with no run going (so also while
  -- an actor runs alone under S.only). Records for the coverage of the
  -- default seeds in S.stepped: whether an actor was asleep in a wait, or
  -- parked at an fsync (after its write), at that moment.
  function S.step(ms)
    local waiting, syncing = false, false
    for who, a in pairs(S.actors) do
      if not a.killed and a.wake ~= nil and a.wake > S.now_ns then waiting = true end
      local call = S.pending[who]
      if call and call.op == 'fsync' then syncing = true end
    end
    S.offset_ns = S.offset_ns + math.floor(ms * 1e6 + 0.5)
    table.insert(S.trace, string.format('clock step %+.3f ms', ms))
    table.insert(S.stepped, { ms = ms, waiting = waiting, syncing = syncing })
  end

  -- Seeded steps from `rng`, taken when S.run reaches their pick: up to
  -- three, each up to 30 s either way, and in one run in four one of them
  -- back of an hour
  function S.plan_clock(rng)
    local n = rng:int(0, 3)
    local hour = rng:int(1, 4) == 1
    if hour and n == 0 then n = 1 end
    local plan, at = {}, 0
    for i = 1, n do
      at = at + rng:int(1, 60)
      plan[i] = { at = at, ms = rng:pick({ -1, 1 }) * rng:int(1, 30000) }
    end
    if hour then plan[rng:int(1, n)].ms = -3600000 end
    S.clock_plan = plan
  end

  -- One more step of `ms`, taken before the pick `picks` picks after the
  -- last one, in its place in the plan's order
  function S.step_in(picks, ms)
    local at, i = S.picks + picks, #S.clock_plan + 1
    while i > 1 and S.clock_plan[i - 1].at > at do i = i - 1 end
    table.insert(S.clock_plan, i, { at = at, ms = ms })
  end

  -- A time stamp from the wall clock, the monotonic one advanced 1 µs: one
  -- per fs call that stamps
  local given = {}
  local function tick()
    S.now_ns = S.now_ns + 1000
    local w = wall_ns()
    while given[w] do w = w + 1 end
    given[w] = true
    local sec, nsec = split(w)
    return { sec = sec, nsec = nsec }
  end
  local function stat_of(f)
    return { dev = 1, ino = f.ino, size = #f.data, mtime = f.mtime, ctime = f.ctime, type = 'file',
      mode = 0x8000 + f.mode }
  end
  local function dir_stat(path)
    local d = S.dirs[path]
    return { dev = 1, ino = d.ino, size = 4096, mtime = d.mtime, ctime = d.ctime, type = 'directory',
      mode = 0x4000 + 448 }
  end
  S.tick = tick
  local function note(what) table.insert(S.trace, (S.actor or 'main') .. ' ' .. what) end
  local function fail(code, path)
    return nil, code .. ': ' .. path, code
  end
  -- The failure of a path that is not there: ENOTDIR where a proper
  -- ancestor of it is a file, else ENOENT. `what` (optional) is traced
  -- with the code.
  local function missing(path, what)
    local code, up = 'ENOENT', parent(path)
    while up and up ~= '' do
      if S.paths[up] then
        code = 'ENOTDIR'
        break
      end
      up = parent(up)
    end
    if what then note(what .. ' -> ' .. code) end
    return fail(code, path)
  end
  local function is_dir(path) return S.dirs[path] ~= nil end
  local function exists(path) return S.paths[path] ~= nil or is_dir(path) end
  -- An entry was created in or removed from the directory `path`, at `t`
  -- (the roots are never stamped)
  local function dir_changed(path, t)
    local d = S.dirs[path or '']
    if type(d) == 'table' then d.mtime, d.ctime = t, t end
  end

  -- Durable state (see S.power_loss), by inode, never by path: a file's
  -- bytes as of its last fsync and the writes since ({ at, data } or
  -- { trunc }); a directory's (the roots are inode 0) entries now, as of its
  -- last fsync, and the changes since. An entry is { file = ino } or
  -- { dir = ino }; a change is the list of { name, entry } one operation
  -- makes in that directory (entry nil: removed), so a rename within a
  -- directory is one.
  local dur = S.durable
  local function sorted(t)
    local keys = {}
    for k in pairs(t) do table.insert(keys, k) end
    table.sort(keys)
    return keys
  end
  -- The inode of the directory `path` (0 for a root), or nil
  local function dir_ino(path)
    local d = S.dirs[path or '']
    if d == true then return 0 end
    return type(d) == 'table' and d.ino or nil
  end
  local function dir_change(path, sets)
    local ino = dir_ino(path)
    local d = ino and dur.dirs[ino]
    if not d then return end
    for _, s in ipairs(sets) do d.entries[s[1]] = s[2] end
    table.insert(d.log, sets)
  end
  local function file_change(ino, change)
    local f = dur.files[ino]
    if f then table.insert(f.log, change) end
  end
  local function sync_file(ino)
    local f, cur = dur.files[ino], S.files[ino]
    if f and cur then f.saved, f.log = cur.data, {} end
  end
  local function sync_dir(ino)
    local d = ino and dur.dirs[ino]
    if d then d.saved, d.log = vim.deepcopy(d.entries), {} end
  end
  -- `data` with `bytes` written at `at` (zero-filled up to it)
  local function apply(data, at, bytes)
    if #data < at then data = data .. string.rep('\0', at - #data) end
    return data:sub(1, at) .. bytes .. data:sub(at + #bytes + 1)
  end
  -- `saved`: made durable at once (state made before the run)
  local function new_dir(path, t, saved)
    local ino = S.next_ino
    S.dirs[path] = { ino = ino, mtime = t, ctime = t }
    S.all_dirs[ino] = S.dirs[path]
    S.next_ino = ino + 1
    dur.dirs[ino] = { entries = {}, saved = {}, log = {} }
    dir_changed(parent(path), t)
    dir_change(parent(path), { { name(path), { dir = ino } } })
    if saved then sync_dir(dir_ino(parent(path))) end
  end
  -- The paths under `dir`, files and directories
  local function under(dir)
    local out, prefix = {}, dir .. '/'
    for p in pairs(S.paths) do
      if p:sub(1, #prefix) == prefix then table.insert(out, p) end
    end
    for p in pairs(S.dirs) do
      if p:sub(1, #prefix) == prefix then table.insert(out, p) end
    end
    table.sort(out)
    return out
  end

  -- Bind `path` to a new file holding `data`, as one step: the file and its
  -- directory stamped, and the ctime of a file it replaces. Durable at once,
  -- as state made before the run is, unless `unsaved` (fs.open's create):
  -- then its bytes and its entry are changes since the last fsync.
  function S.bind(path, data, unsaved)
    local t = tick()
    local old = S.paths[path]
    if old then S.files[old].ctime = t end
    local f = { ino = S.next_ino, data = data, mtime = t, ctime = t, mode = 420 }
    S.next_ino = S.next_ino + 1
    S.files[f.ino] = f
    S.paths[path] = f.ino
    dur.files[f.ino] = { saved = unsaved and '' or data, log = {} }
    if unsaved and data ~= '' then file_change(f.ino, { at = 0, data = data }) end
    dir_changed(parent(path), t)
    dir_change(parent(path), { { name(path), { file = f.ino } } })
    if not unsaved then sync_dir(dir_ino(parent(path))) end
    return f
  end

  -- Make the directory `path` and its parents, as one step each, durable
  function S.mkdirs(path)
    if path == '' or is_dir(path) then return end
    S.mkdirs(parent(path) or '')
    new_dir(path, tick(), true)
  end

  -- Yield to the scheduler before an fs call, when run by an actor (LuaJIT:
  -- coroutine.running() is nil on the main thread). While the actor is
  -- parked here, `call` (the call it is about to make: { op, path, from,
  -- to, fd, data, offset }, as the call has them) is S.pending[actor],
  -- where S.kill finds it; S.calls[actor] counts the calls it parked at.
  local function turn(call)
    if not coroutine.running() then return end
    local who = S.actor
    if who then
      S.pending[who] = call
      S.calls[who] = (S.calls[who] or 0) + 1
    end
    coroutine.yield()
    -- The call is made now: another actor in S.spin() is no longer idle
    S.activity = S.activity + 1
    if who then
      S.pending[who] = nil
      for who_else, a in pairs(S.actors) do
        if who_else ~= who then a.idle = false end
      end
    end
  end

  -- A pending call, as the trace shows it
  local function call_text(call)
    if call.fd then
      local h = S.handles[call.fd]
      return string.format('%s fd %d (%s)', call.op, call.fd, h and name(h.path) or 'closed')
    end
    if call.to then return string.format('%s %s %s', call.op, name(call.from), name(call.to)) end
    return call.op .. ' ' .. name(call.path)
  end

  -- Write `data` through the handle `h`: at the end of the file for an
  -- append handle or without an offset, else at `offset`. Returns where.
  local function put(h, data, offset)
    local f = S.files[h.ino]
    local at = (h.append or offset == nil) and #f.data or offset
    f.data = apply(f.data, at, data)
    file_change(h.ino, { at = at, data = data })
    local t = tick()
    f.mtime, f.ctime = t, t
    return at
  end

  -- Close `fd`, releasing its flock. Returns its handle.
  local function drop(fd)
    local h = S.handles[fd]
    S.handles[fd] = nil
    if h.ino and S.locks[h.ino] == fd then S.locks[h.ino] = nil end
    return h
  end

  local fs = {}
  S.fs = fs

  local function stat_path(op, path)
    turn({ op = op, path = path })
    if is_dir(path) then
      note(op .. ' ' .. name(path) .. ' -> dir')
      return dir_stat(path)
    end
    local ino = S.paths[path]
    if not ino then return missing(path, op .. ' ' .. name(path)) end
    note(op .. ' ' .. name(path) .. ' -> ino ' .. ino)
    return stat_of(S.files[ino])
  end

  function fs.stat(path) return stat_path('stat', path) end

  -- The simulator has no symlinks, so an lstat is a stat with a turn of its own
  function fs.lstat(path) return stat_path('lstat', path) end

  -- The code an open by the current actor fails with under the limit
  -- S.limit_fds set (S.fd_limit), or nil: EMFILE for the victim holding
  -- `limit` or more descriptors, ENFILE for any actor while all of them
  -- together do. Descriptors held count by their owner, directories
  -- included. An open made outside an actor never fails.
  local function fd_fault()
    local lim = S.fd_limit
    if not lim or not S.actor or S.now_ns >= lim.until_ns then return nil end
    if lim.victim and S.actor ~= lim.victim then return nil end
    local held = 0
    for _, h in pairs(S.handles) do
      if not lim.victim or h.owner == lim.victim then held = held + 1 end
    end
    if held < lim.limit then return nil end
    return lim.victim and 'EMFILE' or 'ENFILE'
  end

  -- flags: 'r', 'a', 'a+', 'w', 'wx'
  function fs.open(path, flags, mode)
    turn({ op = 'open', path = path, flags = flags })
    -- Before the path, as open(2) checks the limit before it looks at it
    local code = fd_fault()
    if code then
      table.insert(S.fd_failures, { actor = S.actor, path = path, flags = flags, code = code })
      note(string.format('open %s %s -> %s', name(path), flags, code))
      return fail(code, path)
    end
    local fd = S.next_fd
    if is_dir(path) then
      if flags ~= 'r' then return fail('EISDIR', path) end
      S.next_fd = fd + 1
      S.handles[fd] = { path = path, dir = true, dino = dir_ino(path), owner = S.actor }
      note(string.format('open %s -> fd %d (dir)', name(path), fd))
      return fd
    end
    local ino = S.paths[path]
    if ino and flags == 'wx' then
      note('open ' .. name(path) .. ' -> EEXIST')
      return fail('EEXIST', path)
    end
    if not ino then
      if flags == 'r' or not is_dir(parent(path) or '') then
        return missing(path, 'open ' .. name(path))
      end
      local f = S.bind(path, '', true)
      f.mode = mode or 420
      ino = f.ino
    elseif flags == 'w' then
      local f = S.files[ino]
      local t = tick()
      f.data, f.mtime, f.ctime = '', t, t
      file_change(ino, { trunc = true })
    end
    S.next_fd = fd + 1
    S.handles[fd] = { ino = ino, path = path, append = flags:sub(1, 1) == 'a', owner = S.actor }
    if S.on_open then S.on_open(path, ino) end
    note(string.format('open %s %s -> fd %d (ino %d)', name(path), flags, fd, ino))
    return fd
  end

  function fs.fstat(fd)
    turn({ op = 'fstat', fd = fd })
    local h = S.handles[fd]
    if h.dir then return dir_stat(h.path) end
    local st = stat_of(S.files[h.ino])
    note(string.format('fstat fd %d (%s) -> ino %d size %d', fd, name(h.path), st.ino, st.size))
    return st
  end

  function fs.read(fd, size, offset)
    turn({ op = 'read', fd = fd })
    local h = S.handles[fd]
    local data = S.files[h.ino].data:sub(offset + 1, offset + size)
    note(string.format('read fd %d (%s, ino %d) [%d, +%d) -> %d bytes', fd, name(h.path), h.ino, offset, size,
      #data))
    return data
  end

  -- At the end of the file for an append handle or without an offset,
  -- else at `offset`
  function fs.write(fd, data, offset)
    turn({ op = 'write', fd = fd, data = data, offset = offset })
    local h = S.handles[fd]
    local at = put(h, data, offset)
    note(string.format('write fd %d (%s, ino %d) %d bytes at %d', fd, name(h.path), h.ino, #data, at))
    return #data
  end

  -- Makes the handle's inode durable: a file's bytes, or a directory's
  -- entries (not the entries' files' bytes)
  function fs.fsync(fd)
    turn({ op = 'fsync', fd = fd })
    local h = S.handles[fd]
    if h and h.dir then sync_dir(h.dino) elseif h then sync_file(h.ino) end
    note(string.format('fsync fd %d', fd))
    return true
  end

  function fs.close(fd)
    turn({ op = 'close', fd = fd })
    local h = drop(fd)
    note(string.format('close fd %d (%s)', fd, name(h.path)))
    return true
  end

  -- LOCK_EX|LOCK_NB and LOCK_UN only (all lock.lua calls)
  function fs.flock(fd, op)
    turn({ op = 'flock', fd = fd })
    local h = S.handles[fd]
    local holder = S.locks[h.ino]
    if op == LOCK_UN then
      if holder == fd then S.locks[h.ino] = nil end
      note(string.format('flock fd %d LOCK_UN', fd))
      return true
    end
    assert(op == LOCK_EX_NB, 'the simulated flock takes LOCK_EX|LOCK_NB or LOCK_UN, not ' .. tostring(op))
    if holder ~= nil and holder ~= fd then
      note(string.format('flock fd %d (%s) -> EWOULDBLOCK, held by fd %d', fd, name(h.path), holder))
      if S.actor then S.flock_failed[S.actor] = true end
      return false, M.EAGAIN
    end
    S.locks[h.ino] = fd
    note(string.format('flock fd %d (%s) -> locked', fd, name(h.path)))
    if S.actor and S.flock_failed[S.actor] then
      S.flock_failed[S.actor] = nil
      S.contended = S.contended + 1
    end
    return true
  end

  function fs.link(from, to)
    turn({ op = 'link', from = from, to = to })
    local ino = S.paths[from]
    if not ino then return missing(from) end
    if exists(to) then
      note('link ' .. name(from) .. ' ' .. name(to) .. ' -> EEXIST')
      return fail('EEXIST', to)
    end
    if not is_dir(parent(to) or '') then return missing(to) end
    S.paths[to] = ino
    local t = tick()
    S.files[ino].ctime = t
    dir_changed(parent(to), t)
    dir_change(parent(to), { { name(to), { file = ino } } })
    note(string.format('link %s %s (ino %d)', name(from), name(to), ino))
    return true
  end

  function fs.unlink(path)
    turn({ op = 'unlink', path = path })
    if is_dir(path) then return fail('EISDIR', path) end
    local ino = S.paths[path]
    if not ino then return missing(path) end
    S.paths[path] = nil
    local t = tick()
    S.files[ino].ctime = t
    dir_changed(parent(path), t)
    dir_change(parent(path), { { name(path) } })
    note('unlink ' .. name(path))
    return true
  end

  function fs.mkdir(path)
    turn({ op = 'mkdir', path = path })
    if exists(path) then
      note('mkdir ' .. name(path) .. ' -> EEXIST')
      return fail('EEXIST', path)
    end
    if not is_dir(parent(path) or '') then return missing(path) end
    new_dir(path, tick())
    note('mkdir ' .. name(path))
    return true
  end

  function fs.rmdir(path)
    turn({ op = 'rmdir', path = path })
    if S.paths[path] then return fail('ENOTDIR', path) end
    if not is_dir(path) then return missing(path) end
    if #under(path) > 0 then
      note('rmdir ' .. name(path) .. ' -> ENOTEMPTY')
      return fail('ENOTEMPTY', path)
    end
    S.dirs[path] = nil
    dir_changed(parent(path), tick())
    dir_change(parent(path), { { name(path) } })
    note('rmdir ' .. name(path))
    return true
  end

  function fs.rename(from, to)
    turn({ op = 'rename', from = from, to = to })
    if not exists(from) then return missing(from) end
    if not is_dir(parent(to) or '') then return missing(to) end
    if from == to then return true end
    local t
    if S.paths[from] then
      if is_dir(to) then return fail('EISDIR', to) end
      t = tick()
      if S.paths[to] then S.files[S.paths[to]].ctime = t end
      S.paths[to], S.paths[from] = S.paths[from], nil
      S.files[S.paths[to]].ctime = t
    else
      if S.paths[to] then return fail('ENOTDIR', to) end
      if to:sub(1, #from + 1) == from .. '/' then return fail('EINVAL', to) end
      if is_dir(to) then
        if #under(to) > 0 then return fail('ENOTEMPTY', to) end
        S.dirs[to] = nil
      end
      t = tick()
      for _, p in ipairs(under(from)) do
        local moved = to .. p:sub(#from + 1)
        if S.paths[p] then
          S.paths[moved], S.paths[p] = S.paths[p], nil
        else
          S.dirs[moved], S.dirs[p] = S.dirs[p], nil
        end
      end
      S.dirs[to], S.dirs[from] = S.dirs[from], nil
      S.dirs[to].ctime = t
    end
    local entry = S.paths[to] and { file = S.paths[to] } or { dir = S.dirs[to].ino }
    if (parent(from) or '') == (parent(to) or '') then
      dir_change(parent(from), { { name(from) }, { name(to), entry } })
    else
      dir_change(parent(to), { { name(to), entry } })
      dir_change(parent(from), { { name(from) } })
    end
    dir_changed(parent(from), t)
    dir_changed(parent(to), t)
    note('rename ' .. name(from) .. ' ' .. name(to))
    return true
  end

  -- The simulation has no symlinks: the path without trailing slashes when
  -- it exists
  function fs.realpath(path)
    turn({ op = 'realpath', path = path })
    local real = path:gsub('/+$', '')
    if real == '' and path ~= '' then real = '/' end
    if not exists(real) then
      return missing(path, 'realpath ' .. name(path))
    end
    return real
  end

  -- Set the permission bits of the handle's inode (a directory's are fixed)
  function fs.fchmod(fd, mode)
    turn({ op = 'fchmod', fd = fd })
    local h = S.handles[fd]
    if h.dir then return true end
    local f = S.files[h.ino]
    f.mode = bit.band(mode, 4095)
    f.ctime = tick()
    note(string.format('fchmod fd %d (%s) %o', fd, name(h.path), f.mode))
    return true
  end

  function fs.mkdirp(path, mode)
    if is_dir(path) then return true end
    local p = parent(path)
    if p and p ~= '' and not is_dir(p) then
      local ok, err, code = fs.mkdirp(p, mode)
      if not ok then return nil, err, code end
    end
    local ok, err, code = fs.mkdir(path, mode)
    if ok or (code == 'EEXIST' and is_dir(path)) then return true end
    return nil, err, code
  end

  function fs.list(dir)
    turn({ op = 'list', path = dir })
    if not is_dir(dir) then return missing(dir) end
    local out, prefix = {}, dir .. '/'
    for _, p in ipairs(under(dir)) do
      local rest = p:sub(#prefix + 1)
      if not rest:find('/', 1, true) then table.insert(out, rest) end
    end
    return out
  end

  -- The names in `dir` with their kinds, { name, type }: `file` or
  -- `directory` (the simulator has no other kind)
  function fs.entries(dir)
    turn({ op = 'entries', path = dir })
    if not is_dir(dir) then return missing(dir) end
    local out, prefix = {}, dir .. '/'
    for _, p in ipairs(under(dir)) do
      local rest = p:sub(#prefix + 1)
      if not rest:find('/', 1, true) then
        table.insert(out, { name = rest, type = is_dir(p) and 'directory' or 'file' })
      end
    end
    return out
  end

  -- Each removal is a separate simulated call, so a kill can land between
  -- two entries: see file.disk.rmtree
  function fs.rmtree(path)
    local st, err, code = fs.lstat(path)
    if not st then return nil, err, code end
    local first_err, first_code
    local function failed(ok, e, c)
      if not ok and not first_err then first_err, first_code = e, c end
    end
    if st.type == 'directory' then
      local names, lerr, lcode = fs.list(path)
      failed(names, lerr, lcode)
      for _, n in ipairs(names or {}) do failed(fs.rmtree(path .. '/' .. n)) end
      failed(fs.rmdir(path))
    else
      failed(fs.unlink(path))
    end
    if first_err then return nil, first_err, first_code end
    return true
  end

  -- A store on this simulation, on the review `loc` (default M.LOC): its fs, clock and
  -- wait are S's, its entropy drawn from `rng`, its pid `pid`, alive in the
  -- process table (S.alive) from now on, even if another store had it,
  -- until S.kill kills its actor. Its pid_alive reads that table. Its wait
  -- puts its actor asleep until the clock reaches now plus what it waits,
  -- without moving the clock (see S.run): the holder moves while this
  -- store waits, and it never sleeps. `cache_size` is its snapshot cache
  -- size (state.new: 8 when absent); one given is traced with the pid.
  function S.new_store(rng, pid, loc, cache_size)
    S.alive[pid] = true
    if cache_size then
      table.insert(S.trace, string.format('store %d keeps %d snapshots in memory', pid, cache_size))
    end
    return state.new({
      snapshot_cache_size = cache_size,
      review = function() return loc or M.LOC end,
      fs = fs,
      hrtime = function() return S.now_ns end,
      gettimeofday = function()
        local sec, nsec = S.wall()
        return sec, math.floor(nsec / 1000)
      end,
      time = function() return (S.wall()) end,
      wait = function(ms)
        local a = assert(S.actors[S.actor], 'wait outside an actor')
        a.wake = S.now_ns + ms * 1e6
        table.insert(S.trace, S.actor .. ' wait ' .. ms .. ' ms')
        coroutine.yield()
      end,
      random = function(n)
        local out = {}
        for i = 1, n do out[i] = string.char(rng:int(0, 255)) end
        return table.concat(out)
      end,
      pid = function() return pid end,
      pid_alive = function(p) return S.alive[p] == true end,
    })
  end

  -- Yield from a loop that waits for another actor to change something: the
  -- actor is idle, not picked, until another actor makes an fs call (or
  -- every live actor is asleep or idle, S.run), so the loop re-reads what
  -- it waits for only when something may have changed. A bare
  -- coroutine.yield() stays runnable: the tests' editors yield once between
  -- steps and must still be picked.
  function S.spin()
    local a = assert(S.actors[S.actor], 'spin outside an actor')
    a.idle = true
    coroutine.yield()
  end

  -- Process death: kill the actor `victim` (of this S.run or an earlier
  -- one) where it is parked, as the kernel ends a killed process. The
  -- scheduler never resumes it, so none of its code runs again: no release,
  -- no rmdir, no temp removal. The fs closes every description it opened,
  -- releasing their flocks; its files, directories and bytes stay. A
  -- pending write lands a prefix of its bytes: `bytes` of them, or a seeded
  -- 0 to all; any other pending call never happens. Its store's pid is
  -- dead in the process table from now on, until a later store is given it.
  --
  -- Property. After a kill, the files hold what the dead Neovim would leave
  -- on a real kernel, so the checks against them judge production code,
  -- not the simulator.
  -- - Rule 1, torn at a write only. A real kernel makes each rename, link,
  --   mkdir, rmdir or unlink of a killed process atomic, and a call never
  --   made leaves nothing. Every byte write a store makes on the fs is a
  --   segment append, a new segment's temp, a marker file's temp
  --   (local/.gitignore, events/.gitattributes), a snapshot's temp, the pid
  --   file, or one of adopt's: a copy of a segment in its staging folder (a
  --   new file there, never at a name a reader looks at before the staging
  --   rename), the rebase appended to the last one, or the staged marker's
  --   temp. So the torn bytes a reader can meet are a segment's tail and a
  --   pid file; a torn temp, or a torn staged file, never reaches its name.
  -- - Rule 2, the clocks the stores read. Every timestamp the reader's
  --   stat identity reads is on the wall clock the stores read (S.wall),
  --   and every lock wait's deadline on the monotonic one (S.now_ns): a
  --   segment's ctime moves when its temp name is removed.
  -- Not covered: the wait for the parent to reap: the pid is dead at once,
  -- as a parent that reaps at once would make it; a slow reaper only delays
  -- the break.
  function S.kill(victim, bytes)
    local a = assert(S.actors[victim], 'no actor ' .. tostring(victim))
    assert(not a.killed, victim .. ' is already dead')
    assert(S.actor ~= victim, victim .. ' can not kill itself')
    a.killed = true
    local call = S.pending[victim]
    S.pending[victim] = nil
    local at
    if call and call.op == 'write' then
      local n = bytes or rng:int(0, #call.data)
      at = string.format('%s: %d of %d bytes land', call_text(call), n, #call.data)
      -- No byte written changes nothing, its times included
      if n > 0 then put(S.handles[call.fd], call.data:sub(1, n), call.offset) end
    elseif call then
      at = call_text(call) .. ': not done'
    else
      at = 'no fs call'
    end
    local fds = {}
    for fd, h in pairs(S.handles) do
      if h.owner == victim then table.insert(fds, fd) end
    end
    table.sort(fds)
    for _, fd in ipairs(fds) do drop(fd) end
    local pid = a.store and a.store.services.pid()
    if pid then S.alive[pid] = nil end
    table.insert(S.trace, string.format('kill %s at %s; fds closed: %s%s', victim, at,
      #fds > 0 and table.concat(fds, ',') or 'none', pid and ('; pid ' .. pid .. ' dead') or ''))
  end

  -- Process stall: stop the actor `victim` (of this S.run or an earlier
  -- one) for `ms` of the monotonic clock, as the kernel stops a process
  -- (Ctrl-Z, a debugger): `when` 'before' stops it where it is parked,
  -- before its pending call; 'after' lets that call happen and stops it
  -- right after its result, before it returns to the caller. Default: a
  -- seeded one of the two when a call is pending, else 'before'. The
  -- scheduler resumes it only once the clock has passed its thaw time (so
  -- it counts as asleep, as an actor in a wait does: the idle jump goes to
  -- its thaw time, and an S.only actor frozen stays S.only). Its pid stays
  -- alive and its descriptions, flocks, lock directory and files stay.
  --
  -- Property. A frozen Neovim resumes exactly where it stopped, so the
  -- checks judge the plugin's handling of a stall, not the simulator.
  -- - Rule F1, a stall falls between calls. A stopped process stops on
  --   its way back to user space, after a call returns or before the next,
  --   so each fs call happens whole, never failed nor torn; only the clocks
  --   move meanwhile.
  -- - Rule F2, suspend moves only the wall clock (S.suspend). The
  --   monotonic clock does not count a suspend, so lock deadlines, wake
  --   times and every thaw time resume where they were, while a lock
  --   directory's age, read on the wall clock, has jumped (no store reads
  --   it).
  -- Not covered: a stall inside the plugin's own code between two reads
  -- that make no fs call.
  function S.freeze(victim, ms, when)
    local a = assert(S.actors[victim], 'no actor ' .. tostring(victim))
    assert(not a.killed, victim .. ' is dead')
    assert(S.actor == nil, 'a freeze is made between scheduler picks')
    assert(ms > 0, 'a freeze lasts a positive time')
    assert(not a.freeze_after and not (a.thaw and a.thaw > S.now_ns), victim .. ' is already frozen')
    local call = S.pending[victim]
    when = when or (call and rng:pick({ 'before', 'after' }) or 'before')
    assert(when == 'before' or when == 'after', 'freeze before or after')
    assert(when == 'before' or call, victim .. ' has no pending call to freeze after')
    if when == 'before' then
      a.thaw = S.now_ns + math.floor(ms * 1e6 + 0.5)
    else
      a.freeze_after = ms
    end
    table.insert(S.trace, string.format('freeze %s for %g ms %s %s', victim, ms, when,
      call and call_text(call) or 'no fs call'))
  end

  -- Machine suspend: the wall clock steps forward by `ms` (S.step) and
  -- nothing else moves: the monotonic clock, the wake times and the thaw
  -- times stay as they are (Rule F2, see S.freeze), so an actor frozen
  -- before it is frozen after it. Between two scheduler picks only.
  function S.suspend(ms)
    assert(ms > 0, 'a suspend lasts a positive time')
    table.insert(S.trace, string.format('suspend %g ms', ms))
    S.step(ms)
  end

  -- Descriptor limit: for `ms` of the monotonic clock from now, an open by
  -- the actor `victim` fails EMFILE while it holds `limit` or more
  -- descriptors (directories included); with no victim, an open by any
  -- actor fails ENFILE while all actors together hold that many. The limit
  -- is checked before the path, as on Linux (open(2)), so even an open of a
  -- missing path fails with it. A failed open parks and is traced as any
  -- call, returns nil, '<code>: <path>' and the code, and is recorded in
  -- S.fd_failures ({ actor, path, flags, code }, in order). One limit holds
  -- at a time: a later call replaces it. A power cut clears it.
  --
  -- Property. A failed open leaves the files as they were, and nothing but
  -- an open fails, so the checks judge the plugin's handling of a machine
  -- out of descriptors, not the simulator.
  -- - Rule L1, a failed open changes nothing. The kernel checks the limit
  --   before it creates the file, so no file, directory entry, stamp or
  --   descriptor of its own is left, and neither the clock nor a time moves.
  -- - Rule L2, only opens fail. EMFILE and ENFILE come from taking a new
  --   descriptor: close, flock, fstat, read, write and fsync on one held
  --   still work, and so does every call on a path, so a store can free
  --   what it holds.
  -- Not covered: a limit met by a call other than an open (a pipe, a
  --   socket, a directory listing, which fails EMFILE on Linux too).
  function S.limit_fds(limit, ms, victim)
    assert(ms > 0, 'a limit lasts a positive time')
    S.fd_limit = { limit = limit, until_ns = S.now_ns + math.floor(ms * 1e6 + 0.5), victim = victim }
    table.insert(S.trace, string.format('limit descriptors to %d for %g ms%s', limit, ms,
      victim and (' for ' .. victim) or ' for all'))
  end

  -- Power loss: cut the power between two scheduler picks. Every live actor
  -- ends as S.kill ends it; then the visible fs becomes what the disk
  -- holds, and the machine reboots. `boot_ms` (default 1) is how long the
  -- wall clock runs before the reboot's first read. Returns the report of
  -- what the cut left: files and dirs ({ path, kept, of }: kept of the of
  -- changes since the inode's last fsync), and gone, the paths missing
  -- that stood in a directory that is still there.
  --
  -- Property. After a cut, the files hold what a POSIX disk may keep, so
  -- the checks against them judge the plugin's fsync discipline, not the
  -- simulator.
  -- - Rule P1, only fsync promises. A change survives for certain only once
  --   fsynced: bytes by their inode's fsync, an entry by its directory
  --   inode's (a directory descriptor records its inode when opened), so
  --   a hard link or a rename keeps what was promised. Of the changes
  --   since, each file and each directory keeps a seeded oldest-first
  --   prefix: every later change may be lost, from the first unflushed one
  --   of its file or directory on. A file no kept entry names is gone, and
  --   a directory with it and all under it. State made before the run
  --   (S.new, S.mkdirs, a test's S.bind) is durable. An inode keeps the
  --   times and mode it last held.
  -- - Rule P2, a reboot forgets processes. No description or flock
  --   remains, no pid is alive, and the monotonic clock restarts at 0
  --   while the wall clock goes on; the lock's directory and pid file are
  --   files, so they stay as Rule P1 leaves them.
  -- Not covered: a disk that acknowledges a flush it did not do, or tears
  -- a sector (a write is kept whole or not at all); a filesystem that
  -- reorders directory changes across directories in ways an in-order
  -- prefix per directory cannot show (a rename between two directories is
  -- one change in each); a failed fsync (the simulated one always succeeds).
  function S.power_loss(boot_ms)
    assert(S.actor == nil, 'the power is cut between scheduler picks')
    local live = {}
    for who, a in pairs(S.actors) do
      if not a.killed and coroutine.status(a.co) ~= 'dead' then table.insert(live, who) end
    end
    table.sort(live)
    for _, who in ipairs(live) do S.kill(who) end

    local file_path, dir_path, before = {}, {}, {}
    for _, p in ipairs(sorted(S.paths)) do
      before[p] = true
      file_path[S.paths[p]] = file_path[S.paths[p]] or p
    end
    for _, p in ipairs(sorted(S.dirs)) do
      local d = S.dirs[p]
      if type(d) == 'table' then
        before[p] = true
        dir_path[d.ino] = dir_path[d.ino] or p
      end
    end
    local report = { files = {}, dirs = {}, gone = {} }
    local function say(fmt, ...) table.insert(S.trace, 'power loss: ' .. string.format(fmt, ...)) end
    say('the power is cut')

    -- What each inode keeps: its saved state and a seeded prefix of its changes
    for _, ino in ipairs(sorted(dur.files)) do
      local f = dur.files[ino]
      local n = #f.log
      local k = n > 0 and rng:int(0, n) or 0
      local data = f.saved
      for i = 1, k do
        local ch = f.log[i]
        data = ch.trunc and '' or apply(data, ch.at, ch.data)
      end
      S.files[ino].data = data
      if n > 0 then
        local p = file_path[ino] or ('ino ' .. ino)
        table.insert(report.files, { path = p, kept = k, of = n })
        say('%s keeps %d of %d writes since its fsync', p, k, n)
      end
    end
    local kept = {}
    for _, ino in ipairs(sorted(dur.dirs)) do
      local d = dur.dirs[ino]
      local n = #d.log
      local k = n > 0 and rng:int(0, n) or 0
      local entries = vim.deepcopy(d.saved)
      for i = 1, k do
        for _, s in ipairs(d.log[i]) do entries[s[1]] = s[2] end
      end
      kept[ino] = entries
      if n > 0 then
        local p = ino == 0 and '/' or dir_path[ino] or ('dir ino ' .. ino)
        table.insert(report.dirs, { path = p, kept = k, of = n })
        say('dir %s keeps %d of %d changes since its fsync', p, k, n)
      end
    end

    -- The tree the kept entries name, from the roots down: every directory
    -- ever made, so one whose removal was not kept comes back with its
    -- inode and times
    local tables = S.all_dirs
    for p in pairs(S.paths) do S.paths[p] = nil end
    for p in pairs(S.dirs) do S.dirs[p] = nil end
    S.dirs[''], S.dirs['/'] = true, true
    local files, dirs = {}, { [0] = true }
    local function walk(ino, prefix)
      for _, nm in ipairs(sorted(kept[ino])) do
        local e, path = kept[ino][nm], prefix .. '/' .. nm
        if e.file then
          S.paths[path] = e.file
          files[e.file] = true
        elseif tables[e.dir] and not dirs[e.dir] then
          dirs[e.dir] = true
          S.dirs[path] = tables[e.dir]
          walk(e.dir, path)
        end
      end
    end
    walk(0, '')
    for ino in pairs(S.files) do
      if not files[ino] then S.files[ino], dur.files[ino] = nil, nil end
    end
    for ino in pairs(dur.dirs) do
      if not dirs[ino] then dur.dirs[ino], S.all_dirs[ino] = nil, nil end
    end
    -- What the disk holds is now all saved
    for ino, f in pairs(dur.files) do f.saved, f.log = S.files[ino].data, {} end
    for ino, d in pairs(dur.dirs) do d.entries, d.saved, d.log = kept[ino], vim.deepcopy(kept[ino]), {} end
    for _, p in ipairs(sorted(before)) do
      if not (S.paths[p] or type(S.dirs[p]) == 'table') and S.dirs[parent(p) or ''] ~= nil then
        table.insert(report.gone, p)
        say('%s is gone', p)
      end
    end

    -- The reboot
    for fd in pairs(S.handles) do S.handles[fd] = nil end
    for ino in pairs(S.locks) do S.locks[ino] = nil end
    for pid in pairs(S.alive) do S.alive[pid] = nil end
    for who in pairs(S.pending) do S.pending[who] = nil end
    for who in pairs(S.flock_failed) do S.flock_failed[who] = nil end
    for who in pairs(S.actors) do S.actors[who] = nil end
    S.fd_limit = nil
    S.only = nil
    boot_ms = boot_ms or 1
    S.offset_ns = S.offset_ns + S.now_ns + math.floor(boot_ms * 1e6 + 0.5)
    S.now_ns = 0
    say('rebooted after %g ms', boot_ms)
    return report
  end

  -- The scheduler: the seed picks the next live actor ({ name, co, store
  -- (optional) }), each resumed to its next fs call or wait; an actor with a
  -- store runs as that store (store/state.lua's Store:run), so the store
  -- the modules work on is always the running actor's. While S.only names
  -- a live actor, only that one is resumed. Before each pick S.on_step
  -- (optional) is called, with every actor parked: it may kill one
  -- (S.kill), which is never resumed again. Actors may be added to
  -- `actors` while it runs.
  --
  -- Property. Time passes for every simulated Neovim at once, as on a
  -- machine.
  -- - Rule W1, one shared passage of time. Only stamps (1 µs each) and the
  --   idle jump move the clock, never an actor asleep, so two stores
  --   waiting together wait one span, and a lock's 1 s deadline runs over
  --   time the other actors also had. An actor asleep (S.new_store's wait:
  --   until the clock reaches its wake time) is never resumed, so its wait
  --   never returns early; an actor idle (S.spin) is not picked until
  --   another makes an fs call. When every live actor is asleep or idle,
  --   the clock jumps to the earliest wake time and the actors due wake:
  --   an S.only actor asleep is such a moment, and S.only stays. When
  --   every live actor is idle and none asleep, they all re-read what they
  --   wait for once; if that changes nothing, the run is deadlocked.
  function S.run(actors)
    local function runnable(a) return coroutine.status(a.co) ~= 'dead' and not a.killed end
    -- When an actor asleep or frozen is due: once both its wait and its
    -- freeze are over; nil when it is neither
    local function due(a)
      local t
      if a.wake ~= nil and a.wake > S.now_ns then t = a.wake end
      if a.thaw ~= nil and a.thaw > S.now_ns and (t == nil or a.thaw > t) then t = a.thaw end
      return t
    end
    local function asleep(a) return due(a) ~= nil end
    local rechecked
    while true do
      for _, a in ipairs(actors) do S.actors[a.name] = a end
      while S.clock_plan[1] and S.clock_plan[1].at <= S.picks do
        S.step(table.remove(S.clock_plan, 1).ms)
      end
      if S.on_step then S.on_step() end
      local live = {}
      for _, a in ipairs(actors) do
        if runnable(a) and (S.only == nil or S.only == a.name) then table.insert(live, a) end
      end
      if #live == 0 and S.only ~= nil then
        S.only = nil
        for _, a in ipairs(actors) do
          if runnable(a) then table.insert(live, a) end
        end
      end
      if #live == 0 then
        S.actor = nil
        return
      end
      local ready = {}
      for _, a in ipairs(live) do
        if not asleep(a) and not a.idle then table.insert(ready, a) end
      end
      if #ready == 0 then
        local wake
        for _, a in ipairs(live) do
          local t = due(a)
          if t and (wake == nil or t < wake) then wake = t end
        end
        if wake then
          S.now_ns = wake
        else
          if rechecked == S.activity then
            local names = {}
            for _, a in ipairs(live) do table.insert(names, a.name) end
            error('deadlock: every live actor (' .. table.concat(names, ', ') .. ') is idle and none can wake', 0)
          end
          rechecked = S.activity
          for _, a in ipairs(live) do a.idle = false end
        end
        for _, a in ipairs(live) do
          if not asleep(a) and not a.idle then table.insert(ready, a) end
        end
      end
      local a = ready[rng:int(1, #ready)]
      S.picks = S.picks + 1
      a.wake = nil
      if a.thaw ~= nil then
        a.thaw = nil
        table.insert(S.trace, 'thaw ' .. a.name)
      end
      S.actor = a.name
      local ok, err
      if a.store then
        ok, err = a.store:run(coroutine.resume, a.co)
      else
        ok, err = coroutine.resume(a.co)
      end
      S.actor = nil
      if not ok then error(a.name .. ': ' .. debug.traceback(a.co, tostring(err)), 0) end
    end
  end

  -- An actor frozen right after a call (S.freeze 'after') stops as the
  -- call returns, before its caller sees the result
  local function stop_after(...)
    local a = coroutine.running() and S.actors[S.actor]
    if a and a.freeze_after then
      a.thaw, a.freeze_after = S.now_ns + math.floor(a.freeze_after * 1e6 + 0.5), nil
      coroutine.yield()
    end
    return ...
  end
  for k, f in pairs(fs) do
    if type(f) == 'function' then fs[k] = function(...) return stop_after(f(...)) end end
  end

  return S
end

return M
