-- The plugin's process state, gathered into one store: what the store's
-- modules (journal, sync, location, view, lock, log) would otherwise keep in
-- module locals, and the process services they read through it: the
-- review, the fs its journal is reached through, the clock, the wait,
-- entropy and process identity. The default
-- store is the plugin's; the modules read and write the current store:
-- the default one, or another (M.new) while it runs (Store:run).
local M = {}

local uv = vim.uv or vim.loop

-- The pids of the stores made in this process (see M.new): alive for as
-- long as the process is
local live = {}

-- The default store's services: the process's own, looked up at each call
local default_services = {
  -- The review the store works on (a store/location)
  review = function() return require('review.store.location').resolve() end,
  -- The fs the review's journal and lock files are reached through (a
  -- table of file.disk's functions, not a function)
  fs = require('review.file').disk,
  hrtime = function() return uv.hrtime() end,
  gettimeofday = function() return uv.gettimeofday() end,
  time = function() return os.time() end,
  wait = function(ms) uv.sleep(ms) end,
  -- `n` random bytes
  random = function(n) return assert(uv.random(n)) end,
  pid = function() return uv.os_getpid() end,
  -- Whether the process `pid` (another than this store's) is alive
  pid_alive = function(pid) return live[pid] or require('review.log').pid_alive(pid) end,
}

local Store = {}
Store.__index = Store

-- The snapshot cache's size (entries) of a store given none
local DEFAULT_SNAPSHOT_CACHE_SIZE = 8

local default = setmetatable({ slots = {}, services = default_services, shown = true,
  snapshot_cache_size = DEFAULT_SNAPSHOT_CACHE_SIZE }, Store)
local current = default

-- Pids for stores made without one: above any real pid (Linux caps them at
-- 2^22), so no two stores of a process share the mkdir lock's pid. Only for
-- a store whose review no other process opens: a shared review's store needs
-- the real pid, which others check (scope.lua gives its stores it)
local next_pid = 0x40000000

-- A new store: its own copy of the modules' state (an empty review in
-- memory, its own sync, comment list, event counter, nonce and held locks),
-- on the review and services in `services`: review (required: a function
-- returning a store/location), fs, hrtime, gettimeofday, time, wait,
-- random, pid, pid_alive, each defaulting to the default store's. Without
-- a pid it is given one of its own, which every store of the process takes
-- for alive. `snapshot_cache_size` (a whole number of entries, default 8)
-- is how many recently read snapshots it keeps in memory; 0 keeps none.
-- `shown` (default false): a change to the store's comments redraws the
-- signs (see store/view.lua render): the review of the files shown in the
-- buffers (scope.lua). A change also reaches the subscribers of its review.
function M.new(services)
  assert(services and type(services.review) == 'function', 'a store needs a review')
  local svc = {}
  for name, fn in pairs(default_services) do svc[name] = services[name] or fn end
  if not services.pid then
    next_pid = next_pid + 1
    local pid = next_pid
    svc.pid = function() return pid end
  end
  live[svc.pid()] = true
  return setmetatable({ slots = {}, services = svc, shown = services.shown == true,
    snapshot_cache_size = services.snapshot_cache_size or DEFAULT_SNAPSHOT_CACHE_SIZE }, Store)
end

-- Call fn(...) with this store as the one the modules work on (so
-- store.add, store.all and the rest act on it), restoring the previous one
-- after, even if fn errors.
-- Returns: what fn returns
function Store:run(fn, ...)
  local prev = current
  current = self
  local res = vim.F.pack_len(pcall(fn, ...))
  current = prev
  if not res[1] then error(res[2], 0) end
  return unpack(res, 2, res.n)
end

-- The default store
function M.default() return default end

-- The store the modules work on now
function M.current() return current end

-- The current store's services, by name
function M.review() return current.services.review() end
function M.fs() return current.services.fs end
function M.hrtime() return current.services.hrtime() end
function M.gettimeofday() return current.services.gettimeofday() end
function M.time() return current.services.time() end
function M.wait(ms) return current.services.wait(ms) end
function M.random(n) return current.services.random(n) end
function M.pid() return current.services.pid() end
function M.pid_alive(pid) return current.services.pid_alive(pid) end
function M.snapshot_cache_size() return current.snapshot_cache_size end

-- A store slot: the state module `name` keeps in every store, made by
-- init() on first use. Returns a function giving that state of `store`
-- (default: the current store).
function M.slot(name, init)
  return function(store)
    local slots = (store or current).slots
    local s = slots[name]
    if s == nil then
      s = init()
      slots[name] = s
    end
    return s
  end
end

return M
