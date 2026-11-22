-- The plugin's process state, gathered into one store: what the store's
-- modules (journal, sync, location, view, lock, log) would otherwise keep in
-- module locals. The default store is the plugin's; the modules read and
-- write the current store, which is the default one.
local M = {}

local default = { slots = {} }
local current = default

-- The default store
function M.default() return default end

-- The store the modules work on now
function M.current() return current end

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
