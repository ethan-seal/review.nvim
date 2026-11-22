-- The plugin's process state, gathered into one store: what the store's
-- modules (journal, sync, location, view, lock, log) would otherwise keep in
-- module locals, and the process services they read through it: the
-- review, the clock, the wait, entropy and process identity. The default
-- store is the plugin's; the modules read and write the current store,
-- which is the default one.
local M = {}

local uv = vim.uv or vim.loop

-- The default store's services: the process's own, looked up at each call
local default_services = {
  -- The review the store works on (a store/location)
  review = function() return require('quickfix-review.store.location').resolve() end,
  hrtime = function() return uv.hrtime() end,
  gettimeofday = function() return uv.gettimeofday() end,
  time = function() return os.time() end,
  wait = function(ms) uv.sleep(ms) end,
  -- `n` random bytes
  random = function(n) return assert(uv.random(n)) end,
  pid = function() return uv.os_getpid() end,
  -- Whether the process `pid` (another than this store's) is alive
  pid_alive = function(pid) return require('quickfix-review.log').pid_alive(pid) end,
}

local default = { slots = {}, services = default_services }
local current = default

-- The default store
function M.default() return default end

-- The store the modules work on now
function M.current() return current end

-- The current store's services, by name
function M.review() return current.services.review() end
function M.hrtime() return current.services.hrtime() end
function M.gettimeofday() return current.services.gettimeofday() end
function M.time() return current.services.time() end
function M.wait(ms) return current.services.wait(ms) end
function M.random(n) return current.services.random(n) end
function M.pid() return current.services.pid() end
function M.pid_alive(pid) return current.services.pid_alive(pid) end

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
