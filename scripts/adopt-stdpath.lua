-- Move every git project's review from its old stdpath('data') dir into the
-- repo, by running :ReviewAdopt for it:
--
--   nvim --clean -l scripts/adopt-stdpath.lua [--dry-run] [search dir ...]
--
-- Each dir under stdpath('data')/quickfix-review is named <name>-<hash> after
-- its project root. The root is found by looking for a dir called <name>
-- under the search dirs (default: $HOME, 6 levels deep) whose storage dir is
-- that one. A root that is not a git toplevel keeps its review in stdpath, as
-- the plugin does. A repo that already holds a review is left alone: adopt
-- only copies into a project with none. The old dirs are only read, never
-- moved or deleted. Exit codes: 0 every review adopted or skipped, 1 an adopt
-- failed.
local source = debug.getinfo(1, 'S').source:gsub('^@', '')
local plugin = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.fnamemodify(source, ':p')), ':h:h')
vim.opt.rtp:prepend(plugin)
local location = require('quickfix-review.store.location')
local uv = vim.uv or vim.loop

local dry_run = false
local search = {}
for _, a in ipairs(arg) do
  if a == '--dry-run' then
    dry_run = true
  else
    table.insert(search, (vim.fn.fnamemodify(a, ':p'):gsub('/$', '')))
  end
end
if #search == 0 then search = { uv.os_homedir() } end

local SKIP = { node_modules = true, ['.git'] = true, ['.cache'] = true }
local DEPTH = 6

-- The realpaths of the dirs named `name` under the search dirs
local function candidates(name)
  local out = {}
  for _, top in ipairs(search) do
    if vim.fn.fnamemodify(top, ':t') == name then table.insert(out, top) end
    local walk = vim.fs.dir(top, { depth = DEPTH, skip = function(d) return not SKIP[vim.fn.fnamemodify(d, ':t')] end })
    for rel, kind in walk do
      if kind == 'directory' and vim.fn.fnamemodify(rel, ':t') == name then
        table.insert(out, top .. '/' .. rel)
      end
    end
  end
  return vim.tbl_map(function(d) return uv.fs_realpath(d) or d end, out)
end

-- The project root whose stdpath storage dir is `dir`, or nil
local function root_of(dir, name)
  for _, c in ipairs(candidates(name)) do
    if location.stdpath_dir(c) == dir then return c end
  end
  return nil
end

local function git_toplevel(dir)
  local r = vim.system({ 'git', '-C', dir, 'rev-parse', '--show-toplevel' }, { text = true }):wait()
  if r.code ~= 0 then return nil end
  return uv.fs_realpath(vim.trim(r.stdout))
end

-- Run :ReviewAdopt `old` in a fresh Neovim whose cwd is `root`
-- Returns: ok, message
local function adopt(root, old)
  local lua = string.format([[
local ok, msg = require('quickfix-review.store').adopt(%q)
io.stdout:write(tostring(msg))
os.exit(ok and 0 or 1)]], old)
  local r = vim.system({ 'nvim', '--clean', '--headless', '--cmd', 'set rtp^=' .. vim.fn.fnameescape(plugin),
    '-c', 'lua ' .. lua }, { cwd = root, text = true }):wait()
  return r.code == 0, vim.trim(r.stdout .. ' ' .. r.stderr)
end

-- The number of comments `qfr.lua export` lists in `root`, or an error text
local function exported(root)
  local r = vim.system({ 'nvim', '--clean', '-l', plugin .. '/scripts/qfr.lua', 'export' }, { cwd = root, text = true })
    :wait()
  if r.code ~= 0 then return 'export failed: ' .. vim.trim(r.stderr) end
  local ok, list = pcall(vim.json.decode, r.stdout)
  return ok and #list or 'export printed no JSON list'
end

local store = vim.fn.stdpath('data') .. '/quickfix-review'
local failed = false
for name, kind in vim.fs.dir(store) do
  local old = store .. '/' .. name
  local base = kind == 'directory' and name:match('^(.+)%-' .. ('%x'):rep(12) .. '$')
  local function say(msg) io.stdout:write(name .. ': ' .. msg .. '\n') end
  if not base then
    -- not a project storage dir
  elseif not location.has_review(location.stdpath_location(old)) then
    say('skipped: no review')
  else
    local root = root_of(old, base)
    local top = root and git_toplevel(root)
    if not root then
      say('skipped: project root not found under ' .. table.concat(search, ', '))
    elseif top ~= root then
      say('skipped: ' .. root .. ' is not a git toplevel, so its review stays here')
    elseif location.has_review(location.repo_location(root .. '/.quickfix-review')) then
      say('skipped: ' .. root .. ' already has a review in the repo')
    elseif dry_run then
      say('would adopt into ' .. root)
    else
      local ok, msg = adopt(root, old)
      if ok then
        say(msg .. '; export lists ' .. tostring(exported(root)) .. ' comments')
      else
        failed = true
        say('adopt FAILED: ' .. msg)
      end
    end
  end
end
os.exit(failed and 1 or 0)
