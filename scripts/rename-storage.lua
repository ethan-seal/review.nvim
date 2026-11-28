-- Move reviews from the storage names used before the plugin was renamed
-- (quickfix-review) to the current ones (review):
--
--   nvim --clean -l scripts/rename-storage.lua [--dry-run] [search dir ...]
--
-- 1. stdpath('data')/quickfix-review/ becomes stdpath('data')/review/. If the
--    new dir already exists, each entry is moved into it on its own, and an
--    entry whose name is already taken there is left in place.
-- 2. Every <root>/.quickfix-review/ under the search dirs (default: $HOME,
--    6 levels deep) becomes <root>/.review/, unless <root>/.review exists. In
--    a git repo whose old dir has tracked files the move is `git mv`, so the
--    rename is staged (never committed); otherwise it is a plain rename.
--    Lines of the repo's own .gitignore or .gitattributes that name
--    .quickfix-review are listed, not changed: the plugin never writes them.
--
-- Close every Neovim that has the plugin loaded first: one left open keeps
-- writing to the old dir. Exit codes: 0 everything moved or skipped, 1 a move
-- failed or was refused.
local uv = vim.uv or vim.loop

local OLD_DIR, NEW_DIR = '.quickfix-review', '.review'
local OLD_DATA, NEW_DATA = 'quickfix-review', 'review'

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

local SKIP = { node_modules = true, ['.git'] = true, ['.cache'] = true, [OLD_DIR] = true, [NEW_DIR] = true }
local DEPTH = 6

local failed = false
local function say(msg) io.stdout:write(msg .. '\n') end
local function fail(msg)
  failed = true
  say(msg)
end

local function exists(path) return uv.fs_lstat(path) ~= nil end

-- Rename `from` to `to` (unless --dry-run); reports and returns whether it worked
local function move(from, to)
  if dry_run then
    say('would move ' .. from .. ' -> ' .. to)
    return true
  end
  local ok, err = uv.fs_rename(from, to)
  if not ok then
    fail('FAILED to move ' .. from .. ' -> ' .. to .. ': ' .. tostring(err))
    return false
  end
  say('moved ' .. from .. ' -> ' .. to)
  return true
end

-- 1. stdpath('data')
local data = vim.fn.stdpath('data')
local old_data, new_data = data .. '/' .. OLD_DATA, data .. '/' .. NEW_DATA
if vim.fn.isdirectory(old_data) == 1 then
  if not exists(new_data) then
    move(old_data, new_data)
  else
    local left = false
    for name in vim.fs.dir(old_data) do
      if exists(new_data .. '/' .. name) then
        left = true
        fail('refused: ' .. new_data .. '/' .. name .. ' exists, so ' .. old_data .. '/' .. name .. ' stays')
      else
        move(old_data .. '/' .. name, new_data .. '/' .. name)
      end
    end
    if not left and not dry_run then uv.fs_rmdir(old_data) end
  end
end

-- 2. In-project dirs
local function git(root, ...)
  return vim.system({ 'git', '-C', root, ... }, { text = true }):wait()
end

local function tracked(root)
  local r = git(root, 'ls-files', '--', OLD_DIR)
  return r.code == 0 and r.stdout ~= ''
end

local function report_ignores(root)
  for _, f in ipairs({ '.gitignore', '.gitattributes' }) do
    local path = root .. '/' .. f
    if vim.fn.filereadable(path) == 1 then
      for n, line in ipairs(vim.fn.readfile(path)) do
        if line:find(OLD_DIR, 1, true) then
          say('  update ' .. path .. ':' .. n .. ': ' .. line)
        end
      end
    end
  end
end

local roots = {}
for _, top in ipairs(search) do
  local walk = vim.fs.dir(top, { depth = DEPTH, skip = function(d) return not SKIP[vim.fn.fnamemodify(d, ':t')] end })
  if vim.fn.fnamemodify(top, ':t') == OLD_DIR then table.insert(roots, vim.fn.fnamemodify(top, ':h')) end
  for rel, kind in walk do
    if kind == 'directory' and vim.fn.fnamemodify(rel, ':t') == OLD_DIR then
      table.insert(roots, vim.fn.fnamemodify(top .. '/' .. rel, ':h'))
    end
  end
end

for _, root in ipairs(roots) do
  local from, to = root .. '/' .. OLD_DIR, root .. '/' .. NEW_DIR
  if exists(to) then
    fail('refused: ' .. to .. ' exists, so ' .. from .. ' stays')
  elseif tracked(root) then
    if dry_run then
      say('would git mv ' .. from .. ' -> ' .. to)
    else
      local r = git(root, 'mv', OLD_DIR, NEW_DIR)
      if r.code == 0 then
        say('git mv ' .. from .. ' -> ' .. to .. ' (staged, not committed)')
      else
        fail('FAILED to git mv ' .. from .. ': ' .. vim.trim(r.stderr))
      end
    end
    report_ignores(root)
  else
    move(from, to)
    report_ignores(root)
  end
end

os.exit(failed and 1 or 0)
