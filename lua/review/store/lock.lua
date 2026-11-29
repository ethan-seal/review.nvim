-- The storage lock of a review: flock(2) on its lock file (loc.flock), which
-- the kernel releases when the holder exits, however it exits, and inside it
-- the mkdir lock (loc.lock), so a process that took only the mkdir lock (one
-- whose flock failed) is excluded too. Where LuaJIT's
-- FFI is missing, or on Windows, the mkdir lock alone is used; so it is, with
-- a warning, for a lock file whose flock fails with anything but contention
-- (a filesystem that refuses flock): for the session, except for ENOLCK,
-- which falls back for that call only. See docs/journal.md#locking.
-- Every file the lock touches is reached through an fs (default file.disk).
local M = {}

local file = require('review.file')
local state = require('review.store.state')

local WAIT_MS = 1000

-- This module's state, per store (store/state.lua):
-- held: the lock paths the store holds, each to its fd (true for the mkdir
--   lock): a nested with_lock on a held path runs under the outer lock
-- flock_unsupported: the flock paths whose flock failed with anything but
--   contention or ENOLCK: their review takes the mkdir lock alone, for the
--   rest of the session. ENOLCK falls back for that call only; flock is
--   tried again on the next.
local st = state.slot('lock', function() return { held = {}, flock_unsupported = {} } end)

-- Whether `store` (default: the default store) holds the lock at `path`
function M.held(path, store) return st(store or state.default()).held[path] ~= nil end

local function timed_out(path) return false, 'Timed out waiting for the lock ' .. path end

local has_ffi, ffi = pcall(require, 'ffi')
if has_ffi then
  -- Raises if already declared (by another plugin, or a reload of this one)
  pcall(ffi.cdef, 'int flock(int fd, int op);')
  pcall(ffi.cdef, 'char *strerror(int errnum);')
end

local LOCK_EX_NB, LOCK_UN = 6, 8 -- LOCK_EX | LOCK_NB, LOCK_UN
-- The errnos of a flock that is only contended: EWOULDBLOCK (EAGAIN on
-- Linux, 11; 35 on macOS and the BSDs), and EINTR
local EAGAIN = (has_ffi and ffi.os == 'Linux') and 11 or 35
local EINTR = 4
-- ENOLCK (no lock available: 37 on Linux, 77 on macOS and the BSDs) is
-- transient, so it is never memoised in flock_unsupported
local ENOLCK = (has_ffi and ffi.os == 'Linux') and 37 or 77

-- The text of errno `e`, or "errno <e>" where strerror can't be called
local function errno_text(e)
  local ok, text = pcall(function() return ffi.string(ffi.C.strerror(e)) end)
  if ok and type(text) == 'string' and text ~= '' then return text .. ' (errno ' .. tostring(e) .. ')' end
  return 'errno ' .. tostring(e)
end

-- Run fn with `path` flock'ed by `store`, through a file description of its
-- own. The file is opened for appending (never
-- truncated nor written: its content is irrelevant) and kept open for as
-- long as the lock is held; closing it releases the lock. Only contention
-- is retried: any other failure returns nil, 'unsupported' and its errno.
local function with_flock(store, path, fn, fs)
  local svc, S = store.services, st(store)
  local fd, err = fs.open(path, 'a', 420) -- 0644
  if not fd then return false, 'Could not lock ' .. path .. ': ' .. tostring(err) end
  local deadline = svc.hrtime() + WAIT_MS * 1e6
  while true do
    -- The errno is read inside fs.flock, before any other call can
    -- overwrite it
    local locked, e = fs.flock(fd, LOCK_EX_NB)
    if locked then break end
    if e ~= EAGAIN and e ~= EINTR then
      fs.close(fd)
      return nil, 'unsupported', e
    end
    if svc.hrtime() > deadline then
      fs.close(fd)
      return timed_out(path)
    end
    svc.wait(10)
  end
  S.held[path] = fd
  local results = { pcall(fn) }
  -- No longer counted as held before the fd is closed
  S.held[path] = nil
  pcall(fs.flock, fd, LOCK_UN)
  fs.close(fd)
  if not results[1] then error(results[2], 0) end
  return true, unpack(results, 2, table.maxn(results))
end

-- The mkdir lock: the fallback where flock isn't available

local function hex(bytes)
  return (bytes:gsub('.', function(c) return string.format('%02x', c:byte()) end))
end

-- The one judge of the pid file in the lock `lockdir`. Returns:
-- 'pid' and the pid, for data starting with its digits and a newline;
-- 'missing', for an open that failed with ENOENT;
-- 'torn', for any other data (empty, a prefix of a pid line, garbage);
-- 'unreadable', for any other failure, one with no error name included: a
--   file that can't be read says nothing about its holder
local function read_pid(lockdir, fs)
  local snap, err, name = file.read(lockdir .. '/pid', nil, nil, fs)
  if not snap then
    if name == 'ENOENT' then return 'missing' end
    return 'unreadable', nil, name or err
  end
  local digits = snap.data:match('^(%d+)\n')
  if digits then return 'pid', tonumber(digits) end
  return 'torn'
end

-- How long holds retries a pid file it can't read, apart from a missing one
local RETRY_MS = 500
local RETRY_EVERY_MS = 10

-- Whether the lock `lockdir` names `store`'s own pid. A pid file that can't
-- be read (EMFILE, EIO) is read again every RETRY_EVERY_MS until RETRY_MS
-- have passed since the first failure: it covers a descriptor shortage
-- that passes. Any other result (a missing, torn or other pid, so a
-- contested release or a moved lock) returns at once.
-- Returns: true or false, or nil and the error, when it stayed unreadable:
-- the lock is left, as it can't be shown to be this store's, which keeps
-- other Neovims waiting on it until this one closes or reads it again
local function holds(store, lockdir, fs)
  local svc = store.services
  local deadline
  while true do
    local kind, pid, why = read_pid(lockdir, fs)
    if kind ~= 'unreadable' then return kind == 'pid' and pid == svc.pid() end
    local now = svc.hrtime()
    deadline = deadline or now + RETRY_MS * 1e6
    if now >= deadline then
      return nil, string.format(
        "Could not read %s/pid (%s): the review's lock stays held by this Neovim. Close this Neovim to free it for the others.",
        lockdir, tostring(why))
    end
    svc.wait(RETRY_EVERY_MS)
  end
end

-- A lock left by a process that is gone. A lock naming a live process is
-- never stale, however old: its holder may be slow or paused, and breaking
-- it would let two writers in. A lock is published with its whole pid (see
-- take), so one whose pid file is missing or torn was left by a crash, a
-- power cut, or an older version: it is stale at once, whatever the clock.
-- An unreadable one is not: its holder may be alive. A lock naming this
-- process is stale: a nested call on a held lock never reaches take
-- (held[]), so it is left by a crash or an earlier process with a reused
-- pid.
-- Returns: stale (boolean), and what read_pid judged it by: its kind and
-- the pid
local function stale(store, lockdir, fs)
  local svc = store.services
  if not fs.stat(lockdir) then return false end
  local kind, pid = read_pid(lockdir, fs)
  if kind == 'missing' or kind == 'torn' then return true, kind end
  if kind == 'unreadable' then return false, kind end
  if pid == svc.pid() then return true, kind, pid end
  return not svc.pid_alive(pid), kind, pid
end

local function unlock(lockdir, fs)
  fs.unlink(lockdir .. '/pid')
  fs.rmdir(lockdir)
end

-- Release a lock `store` took: only while it still names its pid.
-- One broken as stale meanwhile (see break_lock) may be another holder's
-- now, which is left alone. The check and the removal are not atomic, which
-- narrows, but does not close, that window.
local function release(store, lockdir, fs)
  local mine, why = holds(store, lockdir, fs)
  if mine then
    unlock(lockdir, fs)
  elseif mine == nil then
    vim.notify('review: ' .. why, vim.log.levels.ERROR)
  end
end

-- A private folder name beside `lockdir`, for a lock being taken or a
-- broken one set aside: `<lockdir>.<8 hex>.tmp.<pid>`, which the startup
-- sweep (store/maintenance.lua) removes once its pid is dead
local function private_name(store, lockdir)
  local svc = store.services
  return string.format('%s.%s.tmp.%d', lockdir, hex(svc.random(4)), svc.pid())
end

-- Break a stale lock `stale` judged by `kind` and `judged` (the pid, for
-- 'pid'), after reading its pid file again:
-- - missing again: rmdir of the lock path, never a rename. It fails on a
--   lock published since, which is never empty, so a release and a publish
--   between the judging and now are not undone.
-- - the same pid, or torn again: rename it aside, then remove it. Of two
--   processes that both judged it stale, only one rename succeeds, so the
--   other never removes a lock taken since. A folder holding a file cannot
--   be published over, so a lock that reads the same is the same folder
--   unless another breaker removed it meanwhile, which narrows, but does
--   not close, the window in which a fresh lock could be broken; take()
--   recovers from that ('lost').
-- - anything else: the lock was broken and taken again meanwhile: left alone.
local function break_lock(store, lockdir, kind, judged, fs)
  local now, pid = read_pid(lockdir, fs)
  if kind == 'missing' then
    if now == 'missing' then fs.rmdir(lockdir) end
    return
  end
  if now ~= kind or (kind == 'pid' and pid ~= judged) then return end
  local aside = private_name(store, lockdir)
  if fs.rename(lockdir, aside) then unlock(aside, fs) end
end

-- Take `lockdir`. Property: a lock is never broken while the Neovim that
-- took it is running. It holds because:
-- - A lock is whole once published. The lock path only ever receives a
--   folder holding a whole pid file, by one atomic rename: `store` makes a
--   private folder beside it (mode 0700, `<lockdir>.<8 hex>.tmp.<pid>`),
--   writes its pid line into it, and renames it onto `lockdir`. A failed
--   open or short write never renames. Only then is the pid read back
--   ('ok' only if it is its own), so a running holder's lock always reads
--   as its pid.
-- - A lock is removed only as judged. A missing pid file (a release
--   half-way, a crash, an older version) is acted on only by rmdir, which
--   fails on a lock published since, never empty; a pid or torn file is
--   read again before the rename aside, and a folder holding a file cannot
--   be published over, so a lock that reads the same is the same folder
--   unless another breaker removed it meanwhile (see break_lock).
-- - An unreadable lock is held. A failure other than ENOENT never reads as
--   missing or torn, so EMFILE or EIO on a live holder's pid file times
--   out instead of breaking it.
-- Not covered: a dead lock judged by two breakers, the first removing it
-- and a taker publishing between the second's re-read and its rename.
-- A Neovim killed before the rename leaves its private folder, and no lock:
-- the next startup sweeps it once its pid is dead (store/maintenance.lua).
-- A rename onto an empty folder replaces it; onto one holding a file it
-- fails, so a lock another process holds is never replaced.
-- Returns: 'ok', 'busy' (a folder is at `lockdir`), 'lost' (not published,
-- or someone else's now), or nil and an error
local function take(store, lockdir, fs)
  local me = store.services.pid()
  local priv = private_name(store, lockdir)
  local ok, err = fs.mkdir(priv, 448) -- 0700
  if not ok then return nil, 'Could not lock ' .. lockdir .. ': ' .. tostring(err) end
  local line = tostring(me) .. '\n'
  local fd = fs.open(priv .. '/pid', 'w', 420)
  local wrote = fd and fs.write(fd, line, 0) == #line
  if fd then fs.close(fd) end
  if not wrote then
    unlock(priv, fs)
    return nil, 'Could not lock ' .. lockdir .. ': could not write its pid'
  end
  if not fs.rename(priv, lockdir) then
    unlock(priv, fs)
    -- Windows can't rename onto a folder, and its error for that is
    -- unverified: any folder there is busy, whatever the error
    return fs.stat(lockdir) and 'busy' or 'lost'
  end
  local mine, why = holds(store, lockdir, fs)
  if mine == nil then return nil, why end
  return mine and 'ok' or 'lost'
end

-- The error for an entry at `lockdir` that is not a folder, or nil. Judged
-- by lstat, never stat: a link to a folder would read as a folder, and
-- break_lock would move the link and delete its target's pid file. Never
-- waited on, judged stale or touched: moving a user's file is not ours.
local function not_a_folder(lockdir, fs)
  local entry = fs.lstat(lockdir)
  if not entry or entry.type == 'directory' then return nil end
  local kind = entry.type == 'link' and 'a symbolic link' or 'a file'
  return "The review's lock " .. lockdir .. ' is ' .. kind .. ', not a folder. Remove it and try again.'
end

-- Run fn with `lockdir` held by `store`: published with its pid inside. A
-- stale lock (see stale) is broken; one whose holder is alive, however old,
-- is waited on for up to a second. A file or link at `lockdir` is refused
-- at once (see not_a_folder).
local function with_mkdir(store, lockdir, fn, fs)
  local svc, S = store.services, st(store)
  local deadline = svc.hrtime() + WAIT_MS * 1e6
  while true do
    local got, err = take(store, lockdir, fs)
    if got == 'ok' then break end
    local refusal = not_a_folder(lockdir, fs)
    if refusal then return false, refusal end
    if not got then return false, err end
    local is_stale, kind, judged = false, nil, nil
    if got == 'busy' then is_stale, kind, judged = stale(store, lockdir, fs) end
    if is_stale then
      break_lock(store, lockdir, kind, judged, fs)
      -- A lock that can't be broken (its rename keeps failing) is not
      -- retried forever
      if svc.hrtime() > deadline then return timed_out(lockdir) end
    elseif svc.hrtime() > deadline then
      return timed_out(lockdir)
    else
      svc.wait(5)
    end
  end
  S.held[lockdir] = true
  local results = { pcall(fn) }
  S.held[lockdir] = nil
  release(store, lockdir, fs)
  if not results[1] then error(results[2], 0) end
  return true, unpack(results, 2, table.maxn(results))
end

-- 'flock', or 'mkdir' where flock can't be called
M.backend = (has_ffi and vim.fn.has('win32') == 0) and 'flock' or 'mkdir'

-- Run fn with the lock of the review at `loc` (a store/location) held: the
-- flock, and inside it the mkdir lock (loc.lock), so a process holding only
-- the mkdir lock (one whose flock failed) and one on the
-- flock exclude each other. A lock another process holds is waited on for up
-- to a second each. Nested calls on the same review run under the outer
-- lock; another review's lock is taken as usual. Where flock fails with
-- anything but contention, the mkdir lock alone is taken instead, with one
-- warning: from then on, except after ENOLCK, where flock is tried again on
-- the next call.
-- `store` (default: the default store) is the one taking it: its own held
-- locks, pid, clock and wait. `fs` (default file.disk) reaches its files.
-- Returns: true and fn's results, or false and an error (fn not run)
function M.with_lock(loc, fn, store, fs)
  store = store or state.default()
  fs = fs or file.disk
  -- Either lock held means this store holds the review: after a fallback
  -- (ENOLCK) the flock would be tried again, and the mkdir lock under it
  -- would judge its own pid stale and break the outer lock
  local S = st(store)
  local held, flock_unsupported = S.held, S.flock_unsupported
  if held[loc.lock] or held[loc.flock] then return true, fn() end
  if M.backend ~= 'flock' or flock_unsupported[loc.flock] then return with_mkdir(store, loc.lock, fn, fs) end
  local r = vim.F.pack_len(with_flock(store, loc.flock, function()
    return vim.F.pack_len(with_mkdir(store, loc.lock, fn, fs))
  end, fs))
  if r[1] == true then return unpack(r[2], 1, r[2].n) end
  if r[1] == nil and r[2] == 'unsupported' then
    if r[3] ~= ENOLCK then flock_unsupported[loc.flock] = true end
    require('review.notify').once(
      'lock-flock:' .. loc.flock,
      'flock on ' .. loc.flock .. ' failed (' .. errno_text(r[3]) .. '); using the mkdir lock ' .. tostring(loc.lock) .. ' instead',
      vim.log.levels.WARN
    )
    return with_mkdir(store, loc.lock, fn, fs)
  end
  return unpack(r, 1, r.n)
end

return M
