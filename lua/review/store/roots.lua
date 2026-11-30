-- The registry of project roots that hold an in-repo review: one JSON file,
-- stdpath('data')/review/roots.json, shared by every Neovim on the machine,
-- so a tool can find the reviews that live in repos (a listing of the data
-- dir shows only the reviews kept outside one). Roots and dirs only: never
-- a comment, a count or a snapshot.
--
--   [{"root":"/home/me/src/app","dir":"/home/me/src/app/.review","last_seen":1762548895}]
--
-- The file is read, changed and written under the registry's own lock
-- (roots.lock and roots.json.lock beside it), never while a review's lock is
-- held. It is only ever added to or refreshed, never pruned: list() leaves
-- out an entry whose dir is gone.
local M = {}

local file = require('review.file')
local lock = require('review.store.lock')
local storage = require('review.storage')

-- The roots registered this session, by registry path and root: an entry is
-- written on the first change to a review per session, not on every one
local registered = {}

local function registry_dir()
  return vim.fn.stdpath('data') .. '/review'
end

-- The registry file's path
function M.path()
  return registry_dir() .. '/roots.json'
end

-- Parse the registry file's text
-- Returns: the entries (a list of { root, dir, last_seen }), or nil and why
local function parse(text)
  local ok, data = pcall(vim.json.decode, text)
  if not ok then return nil, 'not valid JSON' end
  if type(data) ~= 'table' or (next(data) ~= nil and not vim.islist(data)) then
    return nil, 'not a JSON array'
  end
  local out = {}
  for _, e in ipairs(data) do
    if type(e) == 'table' and type(e.root) == 'string' and e.root ~= ''
        and type(e.dir) == 'string' and type(e.last_seen) == 'number' then
      table.insert(out, { root = e.root, dir = e.dir, last_seen = e.last_seen })
    end
  end
  return out
end

-- The entries of the file at `path`
-- Returns: the entries ({} when there is no file), or nil and why when the
-- file exists but can't be read or isn't a registry
local function read_entries(path)
  local snap, err, code = file.read(path)
  if not snap then
    if code == 'ENOENT' then return {} end
    return nil, err
  end
  local entries, why = parse(snap.data)
  if not entries then return nil, path .. ' is ' .. why end
  return entries
end

-- `entries` as the file's text: a JSON array on one line, each entry's keys in
-- the order root, dir, last_seen
-- Returns: string
function M.encode(entries)
  local parts = {}
  for i, e in ipairs(entries) do
    parts[i] = string.format('{"root":%s,"dir":%s,"last_seen":%s}',
      vim.json.encode(e.root), vim.json.encode(e.dir), string.format('%d', e.last_seen))
  end
  return '[' .. table.concat(parts, ',') .. ']'
end

-- Record the in-repo review at `loc` (a store/location) under its root, with
-- the time now, at most once per session per root (a failed attempt is made
-- again on the next call). Not an in-repo location: nothing is done.
-- Returns: ok (boolean), err (string or nil)
function M.register(loc)
  if not loc or not loc.in_repo or type(loc.root) ~= 'string' then return true end
  local path = M.path()
  local key = path .. '\0' .. loc.root
  if registered[key] then return true end

  local made, merr = file.disk.mkdirp(registry_dir())
  if not made then return false, tostring(merr) end
  local reg = { lock = registry_dir() .. '/roots.lock', flock = path .. '.lock' }
  local ok, res, err = lock.with_lock(reg, function()
    local entries, rerr = read_entries(path)
    if not entries then return false, rerr end
    local now = os.time()
    local found = false
    for _, e in ipairs(entries) do
      if e.root == loc.root then
        e.dir, e.last_seen, found = loc.dir, now, true
      end
    end
    if not found then table.insert(entries, { root = loc.root, dir = loc.dir, last_seen = now }) end
    table.sort(entries, function(a, b) return a.root < b.root end)
    return storage.atomic_write(path, M.encode(entries) .. '\n')
  end)
  -- with_lock: false and its error when fn did not run; else true and fn's
  if not ok then return false, tostring(res) end
  if not res then return false, tostring(err) end
  registered[key] = true
  return true
end

-- The registered roots whose dir exists, sorted by root. A missing or
-- unreadable file is an empty list. The file is only ever replaced whole
-- (atomic_write), so it is read without the lock.
-- Returns: a list of { root, dir, last_seen }
function M.list()
  local entries = read_entries(M.path()) or {}
  local out = {}
  for _, e in ipairs(entries) do
    local stat = vim.uv.fs_stat(e.dir)
    if stat and stat.type == 'directory' then table.insert(out, e) end
  end
  table.sort(out, function(a, b) return a.root < b.root end)
  return out
end

return M
