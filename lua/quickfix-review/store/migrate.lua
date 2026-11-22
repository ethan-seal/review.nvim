-- Opening a review (open): loading its journal, or, with none yet, an
-- empty review, warning when an in-repo review's old stdpath dir still
-- holds one (docs/journal.md). No older review file is read.
local M = {}

local journal = require('quickfix-review.store.journal')
local location = require('quickfix-review.store.location')
local notify = require('quickfix-review.notify')
local segment = require('quickfix-review.store.segment')
local state = require('quickfix-review.store.state')

-- The plugin's root (this file is <root>/lua/quickfix-review/store/migrate.lua),
-- found as scripts/qfr.lua finds it, for the qfr.lua adopt command the
-- moved-to-repo warning gives
local source = (debug.getinfo(1, 'S').source:gsub('^@', ''))
local plugin = vim.fn.fnamemodify(vim.fn.resolve(vim.fn.fnamemodify(source, ':p')), ':h:h:h:h')

-- Whether the review at `loc` has a journal (any segment), through the
-- store's fs
local function has_journal(loc)
  return #segment.list(loc.events, state.fs()) > 0
end

-- An in-repo review (<root>/.quickfix-review) with no journal whose root
-- still has a review in its old stdpath dir (location.stdpath_dir, the
-- default before reviews moved into the repo): that review is not imported
-- or adopted automatically (adopt only reads it, on qfr.lua adopt). Told
-- once per session per root.
local function moved_to_repo(loc)
  if not loc.in_repo then return end
  local old = location.stdpath_location(location.stdpath_dir(loc.root))
  if not location.has_review(old) then return end
  local r = journal.inspect(old.events) and journal.replay(old.events)
  local msg
  if r then
    msg = string.format("this project's review is now kept in %s; run  nvim --clean -l %s adopt %s  from the"
      .. ' project before adding comments here to bring over the %d comment(s) in the old location', loc.dir,
      vim.fn.shellescape(plugin .. '/scripts/qfr.lua'), vim.fn.shellescape(old.dir), #r.state.comments)
  else
    msg = string.format("this project's review is now kept in %s; the old review at %s can't be read, so"
      .. ' qfr.lua adopt can\'t bring it over; it is left as it is', loc.dir, old.dir)
  end
  notify.once('moved:' .. loc.root, msg, vim.log.levels.WARN)
end

-- Open the review at `loc`: load its journal (every event) through the
-- store's fs, or, with none yet, show an empty review until the first
-- change starts the journal
-- Returns: ok, err, changed (what is shown was replaced)
function M.open(loc)
  local was = journal.mode()
  if has_journal(loc) then
    local ok, err = journal.load(loc, state.fs())
    if not ok then return false, err, was ~= nil end
    return true, nil, true
  end
  moved_to_repo(loc)
  if was ~= nil then
    journal.switch(loc)
    return true, nil, true
  end
  return true, nil, false
end

return M
