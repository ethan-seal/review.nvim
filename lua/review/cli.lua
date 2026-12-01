-- The headless entry point for tools outside Neovim (review exporters,
-- agents answering a review): scripts/qfr.lua runs main() under
-- `nvim --clean -l`. Every read and write goes through the store, so the
-- review is the current project's (from the cwd), found and locked the same
-- way an interactive Neovim finds and locks it.
--
--   export              print the review's comments as a JSON array
--   approved            print the approved comments as a JSON array
--   respond <id> <text> answer comment <id>: add an agent turn to it
--   fixes <id>          print comment <id>'s fix commits as a JSON array
--   clear               remove every comment
--   clear <id>...       remove only the listed comments, all together or none
--   adopt <dir>         copy the review in <dir> into the current project
--   roots               print the registered roots of in-repo reviews as a JSON array
--
-- Only the result goes to stdout; every message (including the store's
-- vim.notify, e.g. a warning) goes to stderr, so stdout
-- can be parsed. setup() is never called: the store works with the default
-- config (the review is <repo>/.review in a git repo, else the
-- project's stdpath('data') dir), so a storage_dir set in a user config is
-- not seen here.
local M = {}

local USAGE = table.concat({
  'usage: nvim --clean -l scripts/qfr.lua <command> [args]',
  '  export              print the current project\'s comments as JSON',
  '  approved            print the approved comments as JSON',
  '  respond <id> <text> answer comment <id> (adds a turn to it)',
  '  fixes <id>          print comment <id>\'s fix commits as JSON',
  '  clear               remove every comment',
  '  clear <id>...       remove only the comments listed (all or none)',
  '  adopt <dir>         copy the review in <dir> into the current project',
  '  roots               print the projects with a review in their repo as JSON',
}, '\n')

local function err(msg)
  io.stderr:write(tostring(msg), '\n')
end

-- Send vim.notify and print to stderr, keeping stdout for the result
-- Returns: a function restoring them
local function quiet_stdout()
  local notify, print = vim.notify, _G.print
  ---@diagnostic disable-next-line: duplicate-set-field -- deliberate override, restored by the returned function
  vim.notify = function(msg) err(msg) end
  _G.print = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    err(table.concat(parts, '\t'))
  end
  return function() vim.notify, _G.print = notify, print end
end

-- Sync the review and return the store. store.all() drops the sync result:
-- a review that can't be read would look empty, so sync first and fail on an
-- error.
-- Returns: the store, or nil after writing the failure to stderr
local function read_store()
  local ok, e = require('review.store.sync').sync()
  if not ok then
    err('review: could not read the review: ' .. tostring(e))
    return nil
  end
  return require('review.store')
end

-- A comment as every command printing comments shows it. `replies` is its
-- turns, oldest first, each { author, kind, text, ts }: text is absent for a
-- textless approve or unapprove, ts for the answer of a record from before
-- turns were kept. `response` is the newest agent text. An unplaced comment
-- (store.unplaced) has null `lnum` and `end_lnum`, and null `filename` when
-- it has none.
local function comment_row(store, c)
  local lnum, end_lnum = vim.NIL, vim.NIL
  if c.lnum ~= nil then lnum, end_lnum = store.range(c) end
  local replies = {}
  for i, t in ipairs(store.turns(c)) do
    replies[i] = { author = t.author, kind = t.kind, text = t.text, ts = t.ts }
  end
  return {
    id = c.id,
    filename = c.filename == nil and vim.NIL or c.filename,
    kind = c.kind,
    body = c.body,
    response = store.last_agent_text(c),
    replies = replies,
    approved = store.is_approved(c),
    lnum = lnum,
    end_lnum = end_lnum,
  }
end

-- Print `list` (comment rows or fix commits) to stdout as a JSON array on one line
local function write_json_array(list)
  -- vim.json.encode({}) has encoded as '{}': an empty list must still be an
  -- array, and so must a row's empty replies. '"replies":{}' can only be
  -- that key: inside a JSON string the quotes would be escaped.
  local json = #list == 0 and '[]' or vim.json.encode(list):gsub('"replies":{}', '"replies":[]')
  io.stdout:write(json, '\n')
end

-- Print the comments `keep` accepts (all without it), read as read_store
-- reads them, then the unplaced ones (store.unplaced) it accepts
-- Returns: the exit code
local function print_comments(keep)
  local store = read_store()
  if not store then return 1 end
  local out = {}
  for _, list in ipairs({ store.all(), store.unplaced() }) do
    for _, c in ipairs(list) do
      if not keep or keep(store, c) then table.insert(out, comment_row(store, c)) end
    end
  end
  write_json_array(out)
  return 0
end

local function export()
  return print_comments()
end

local function approved()
  return print_comments(function(store, c) return store.is_approved(c) end)
end

-- Print the roots registered in roots.json whose review dir still exists
-- (see store/roots.lua): the one command that reads no project's review
local function roots()
  local r = require('review.store.roots')
  io.stdout:write(r.encode(r.list()), '\n')
  return 0
end

local function respond(id, text)
  local res, reason = require('review.store').respond(id, text)
  if res == 'responded' or res == 'unchanged' then return 0 end
  if res == 'missing' then
    err('review: no comment with id ' .. id)
  else
    err('review: could not set the response' .. (reason and (': ' .. tostring(reason)) or ''))
  end
  return 1
end

-- Print the commits whose Review-Comment trailers name comment `id`, as
-- fixes.commits finds them near when the comment was made
-- Returns: the exit code
local function fixes(id)
  local store = read_store()
  if not store then return 1 end
  local c = store.get(id)
  if not c then
    err('review: no comment with id ' .. id)
    return 1
  end
  local commits, e = require('review.fixes').commits(id, { at = c.created_at })
  if not commits then
    err('review: could not look up fixes: ' .. tostring(e))
    return 1
  end
  write_json_array(commits)
  return 0
end

-- `ids`: the comments to remove, or nil for every comment
local function clear(ids)
  local res = require('review.store').clear(ids)
  if type(res) == 'table' then
    err('review: not clearing: no live comment with id ' .. table.concat(res, ', '))
    return 1
  end
  if res then return 0 end
  err('review: could not clear the review')
  return 1
end

-- Copy the review in storage dir `dir` into the current project's, which
-- must hold none, then load it and report the outcome (store/adopt.lua does
-- the copy, its checks and its locking)
-- Returns: the exit code
local function adopt(dir)
  local ok, res = require('review.store.adopt').adopt(dir)
  if not ok then
    err('Not adopting ' .. dir .. ': ' .. tostring(res))
    return 1
  end
  local sok, serr = require('review.store.sync').sync({ full = true })
  if not sok then
    err('Adopted ' .. dir .. ', but could not load it: ' .. tostring(serr))
    return 1
  end
  err(string.format('Adopted the review in %s: %d comments (%d segments copied to %s)', dir,
    #require('review.store.view').comments(), res,
    require('review.store.location').resolve().events))
  return 0
end

-- Run the command in `args` (argv after the script)
-- Returns: the exit code: 0 on success, 1 on failure, 2 on a usage error
function M.main(args)
  local restore = quiet_stdout()
  args = args or {}
  local cmd = args[1]
  local ok, code = pcall(function()
    if cmd == 'export' and #args == 1 then return export() end
    if cmd == 'approved' and #args == 1 then return approved() end
    if cmd == 'clear' and #args == 1 then return clear() end
    if cmd == 'clear' then return clear(vim.list_slice(args, 2)) end
    if cmd == 'fixes' and #args == 2 and args[2] ~= '' then return fixes(args[2]) end
    if cmd == 'adopt' and #args == 2 and args[2] ~= '' then return adopt(args[2]) end
    if cmd == 'roots' and #args == 1 then return roots() end
    if cmd == 'respond' and #args == 3 and args[2] ~= '' and args[3] ~= '' then
      return respond(args[2], args[3])
    end
    err(USAGE)
    return 2
  end)
  restore()
  if not ok then
    err('review: ' .. tostring(code))
    return 1
  end
  return code
end

return M
