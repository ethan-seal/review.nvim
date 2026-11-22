-- A seeded simulated filesystem under a scheduler of coroutines: every fs
-- call (file.disk's names and returns) yields to the scheduler first, when
-- made by an actor, so a seed decides how the actors' calls interleave.
--
-- State: files by inode ({ ino, data, mtime, mode }), the inode each file
-- path is bound to, the directories by path, the open handles (fd -> { ino,
-- path, dir, append }) and the flocks (ino -> the fd holding it).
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
-- - Stores (S.new_store): production stores (store/state.lua) on the
--   review M.LOC, every service of theirs the simulation's.
local M = {}

local state = require('quickfix-review.store.state')

-- The review the simulated stores work on, laid out as a storage_file's
local FILE = '/sim/review.json'
M.LOC = {
  dir = '/sim', lock = FILE .. '.lock', flock = FILE .. '.journal.lock',
  events = FILE .. '.events', snapshots = FILE .. '.snapshots', tmp = nil,
}

local LOCK_EX_NB, LOCK_UN = 6, 8
-- EWOULDBLOCK (EAGAIN on Linux, 11; 35 on macOS and the BSDs), as lock.lua
-- reads it
local has_ffi, ffi = pcall(require, 'ffi')
M.EAGAIN = (has_ffi and ffi.os == 'Linux') and 11 or 35

local function parent(path) return path:match('^(.*)/[^/]+$') end
local function name(path) return vim.fs.basename(path) end

-- A new simulation drawing from `rng` (gen_journal's PRNG)
function M.new(rng)
  local S = { files = {}, paths = {}, dirs = { [''] = true, ['/'] = true }, handles = {}, locks = {}, trace = {},
    clock = 0, now_ns = 0, next_ino = 1, next_fd = 3, actor = nil, flock_failed = {}, contended = 0 }

  local function tick()
    S.clock = S.clock + 1
    return { sec = 1700000000 + S.clock, nsec = S.clock % 1000 }
  end
  local function stat_of(f)
    return { dev = 1, ino = f.ino, size = #f.data, mtime = f.mtime, ctime = f.mtime, type = 'file',
      mode = 0x8000 + f.mode }
  end
  local function dir_stat(path)
    local d = S.dirs[path]
    return { dev = 1, ino = d.ino, size = 4096, mtime = d.mtime, ctime = d.mtime, type = 'directory',
      mode = 0x4000 + 448 }
  end
  S.tick = tick
  local function note(what) table.insert(S.trace, (S.actor or 'main') .. ' ' .. what) end
  local function fail(code, path)
    return nil, code .. ': ' .. path, code
  end
  local function is_dir(path) return S.dirs[path] ~= nil end
  local function exists(path) return S.paths[path] ~= nil or is_dir(path) end
  local function new_dir(path)
    S.dirs[path] = { ino = S.next_ino, mtime = tick() }
    S.next_ino = S.next_ino + 1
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

  -- Bind `path` to a new file holding `data`, as one step
  function S.bind(path, data)
    local f = { ino = S.next_ino, data = data, mtime = tick(), mode = 420 }
    S.next_ino = S.next_ino + 1
    S.files[f.ino] = f
    S.paths[path] = f.ino
    return f
  end

  -- Make the directory `path` and its parents, as one step
  function S.mkdirs(path)
    if path == '' or is_dir(path) then return end
    S.mkdirs(parent(path) or '')
    new_dir(path)
  end

  -- Yield to the scheduler before an fs call, when run by an actor (LuaJIT:
  -- coroutine.running() is nil on the main thread)
  local function turn()
    if coroutine.running() then coroutine.yield() end
  end

  local fs = {}
  S.fs = fs

  function fs.stat(path)
    turn()
    if is_dir(path) then
      note('stat ' .. name(path) .. ' -> dir')
      return dir_stat(path)
    end
    local ino = S.paths[path]
    note('stat ' .. name(path) .. ' -> ' .. (ino and ('ino ' .. ino) or 'ENOENT'))
    if not ino then return fail('ENOENT', path) end
    return stat_of(S.files[ino])
  end

  -- flags: 'r', 'a', 'a+', 'w', 'wx'
  function fs.open(path, flags, mode)
    turn()
    local fd = S.next_fd
    if is_dir(path) then
      if flags ~= 'r' then return fail('EISDIR', path) end
      S.next_fd = fd + 1
      S.handles[fd] = { path = path, dir = true }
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
        note('open ' .. name(path) .. ' -> ENOENT')
        return fail('ENOENT', path)
      end
      local f = S.bind(path, '')
      f.mode = mode or 420
      ino = f.ino
    elseif flags == 'w' then
      local f = S.files[ino]
      f.data, f.mtime = '', tick()
    end
    S.next_fd = fd + 1
    S.handles[fd] = { ino = ino, path = path, append = flags:sub(1, 1) == 'a' }
    if S.on_open then S.on_open(path, ino) end
    note(string.format('open %s %s -> fd %d (ino %d)', name(path), flags, fd, ino))
    return fd
  end

  function fs.fstat(fd)
    turn()
    local h = S.handles[fd]
    if h.dir then return dir_stat(h.path) end
    local st = stat_of(S.files[h.ino])
    note(string.format('fstat fd %d (%s) -> ino %d size %d', fd, name(h.path), st.ino, st.size))
    return st
  end

  function fs.read(fd, size, offset)
    turn()
    local h = S.handles[fd]
    local data = S.files[h.ino].data:sub(offset + 1, offset + size)
    note(string.format('read fd %d (%s, ino %d) [%d, +%d) -> %d bytes', fd, name(h.path), h.ino, offset, size,
      #data))
    return data
  end

  -- At the end of the file for an append handle or without an offset,
  -- else at `offset`
  function fs.write(fd, data, offset)
    turn()
    local h = S.handles[fd]
    local f = S.files[h.ino]
    local at = (h.append or offset == nil) and #f.data or offset
    if #f.data < at then f.data = f.data .. string.rep('\0', at - #f.data) end
    f.data = f.data:sub(1, at) .. data .. f.data:sub(at + #data + 1)
    f.mtime = tick()
    note(string.format('write fd %d (%s, ino %d) %d bytes at %d', fd, name(h.path), h.ino, #data, at))
    return #data
  end

  function fs.fsync(fd)
    turn()
    note(string.format('fsync fd %d', fd))
    return true
  end

  function fs.close(fd)
    turn()
    local h = S.handles[fd]
    S.handles[fd] = nil
    if h.ino and S.locks[h.ino] == fd then S.locks[h.ino] = nil end
    note(string.format('close fd %d (%s)', fd, name(h.path)))
    return true
  end

  -- LOCK_EX|LOCK_NB and LOCK_UN only (all lock.lua calls)
  function fs.flock(fd, op)
    turn()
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
    turn()
    local ino = S.paths[from]
    if not ino then return fail('ENOENT', from) end
    if exists(to) then
      note('link ' .. name(from) .. ' ' .. name(to) .. ' -> EEXIST')
      return fail('EEXIST', to)
    end
    if not is_dir(parent(to) or '') then return fail('ENOENT', to) end
    S.paths[to] = ino
    note(string.format('link %s %s (ino %d)', name(from), name(to), ino))
    return true
  end

  function fs.unlink(path)
    turn()
    if is_dir(path) then return fail('EISDIR', path) end
    if not S.paths[path] then return fail('ENOENT', path) end
    S.paths[path] = nil
    note('unlink ' .. name(path))
    return true
  end

  function fs.mkdir(path)
    turn()
    if exists(path) then
      note('mkdir ' .. name(path) .. ' -> EEXIST')
      return fail('EEXIST', path)
    end
    if not is_dir(parent(path) or '') then return fail('ENOENT', path) end
    new_dir(path)
    note('mkdir ' .. name(path))
    return true
  end

  function fs.rmdir(path)
    turn()
    if S.paths[path] then return fail('ENOTDIR', path) end
    if not is_dir(path) then return fail('ENOENT', path) end
    if #under(path) > 0 then
      note('rmdir ' .. name(path) .. ' -> ENOTEMPTY')
      return fail('ENOTEMPTY', path)
    end
    S.dirs[path] = nil
    note('rmdir ' .. name(path))
    return true
  end

  function fs.rename(from, to)
    turn()
    if not exists(from) then return fail('ENOENT', from) end
    if not is_dir(parent(to) or '') then return fail('ENOENT', to) end
    if from == to then return true end
    if S.paths[from] then
      if is_dir(to) then return fail('EISDIR', to) end
      S.paths[to], S.paths[from] = S.paths[from], nil
    else
      if S.paths[to] then return fail('ENOTDIR', to) end
      if to:sub(1, #from + 1) == from .. '/' then return fail('EINVAL', to) end
      if is_dir(to) then
        if #under(to) > 0 then return fail('ENOTEMPTY', to) end
        S.dirs[to] = nil
      end
      for _, p in ipairs(under(from)) do
        local moved = to .. p:sub(#from + 1)
        if S.paths[p] then
          S.paths[moved], S.paths[p] = S.paths[p], nil
        else
          S.dirs[moved], S.dirs[p] = S.dirs[p], nil
        end
      end
      S.dirs[to], S.dirs[from] = S.dirs[from], nil
    end
    note('rename ' .. name(from) .. ' ' .. name(to))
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
    turn()
    if not is_dir(dir) then return fail('ENOENT', dir) end
    local out, prefix = {}, dir .. '/'
    for _, p in ipairs(under(dir)) do
      local rest = p:sub(#prefix + 1)
      if not rest:find('/', 1, true) then table.insert(out, rest) end
    end
    return out
  end

  -- A store on this simulation, on the review M.LOC: its fs, clock and
  -- wait are S's, its entropy drawn from `rng`, its pid `pid`. Its wait
  -- yields to the scheduler and advances the clock: the holder moves while
  -- this store waits, and it never sleeps.
  function S.new_store(rng, pid)
    return state.new({
      review = function() return M.LOC end,
      fs = fs,
      hrtime = function() return S.now_ns end,
      gettimeofday = function()
        local us = math.floor(S.now_ns / 1000)
        return 1700000000 + math.floor(us / 1e6), us % 1e6
      end,
      time = function() return 1700000000 + math.floor(S.now_ns / 1e9) end,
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

  -- The scheduler: the seed picks the next live actor ({ name, co, store
  -- (optional) }), each resumed to its next fs call or wait; an actor with a
  -- store runs as that store (store/state.lua's Store:run), so the store
  -- the modules work on is always the running actor's. While S.only names
  -- a live actor, only that one is resumed.
  function S.run(actors)
    while true do
      local live = {}
      for _, a in ipairs(actors) do
        if coroutine.status(a.co) ~= 'dead' and (S.only == nil or S.only == a.name) then table.insert(live, a) end
      end
      if #live == 0 and S.only ~= nil then
        S.only = nil
        for _, a in ipairs(actors) do
          if coroutine.status(a.co) ~= 'dead' then table.insert(live, a) end
        end
      end
      if #live == 0 then
        S.actor = nil
        return
      end
      local a = live[rng:int(1, #live)]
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
  return S
end

return M
