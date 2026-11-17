-- Find the commits that fix a review comment. A fix commit names the
-- comments it answers in Review-Comment trailers:
--
--   Fix the off-by-one in segment rollover
--
--   Review-Comment: 3f9a1c0e5b7d2a48
--   Review-Comment: 9c2e77a01b4d6f13
--
-- One id per Review-Comment line is the documented form (what
-- `git commit --trailer 'Review-Comment: <id>'` writes, repeated per id).
-- Several ids on one line, separated by commas or spaces, are also accepted:
--
--   Review-Comment: 3f9a1c0e5b7d2a48, 9c2e77a01b4d6f13
--
-- Nothing is stored on the comment: the link lives in the commit message
-- alone, so it survives an amend or a rebase of the fix commit.
local M = {}

local store = require('quickfix-review.store')
local utils = require('quickfix-review.utils')

-- sha, subject and the Review-Comment trailer values (joined by commas),
-- one commit per line. unfold joins a value wrapped onto continuation lines,
-- whose newline would otherwise split the record across two lines.
local FORMAT = '--format=%H%x1f%s%x1f%(trailers:key=Review-Comment,valueonly,unfold,separator=%x2C)%x1e'

-- The ids a Review-Comment trailer value names: pieces separated by commas
-- and/or whitespace, empty ones dropped
local function parse_ids(value)
  local ids = {}
  for piece in value:gmatch('[^,%s]+') do table.insert(ids, piece) end
  return ids
end

-- { sha, subject, ids } of one line of FORMAT's output, or nil for a line
-- that is not such a record (for example one a user's log config adds)
local function parse_record(line)
  local body = line:match('^(.*)\30$')
  if not body then return nil end
  local sha, subject, value = body:match('^(%x+)\31([^\31]*)\31([^\31]*)$')
  if not sha or #sha ~= 40 then return nil end
  return { sha = sha, subject = subject, ids = parse_ids(value) }
end

-- The commits reachable from HEAD whose Review-Comment trailers name `id`,
-- newest first, each { sha, subject, ids } with ids every id that commit
-- names. `opts.since` (seconds, optional) leaves out commits older than it.
-- git runs in the review's project root with the user's own git config.
-- Returns: the list, or nil, 'git log failed'
function M.commits(id, opts)
  local root = store.root()
  if not root then return nil, 'git log failed' end
  local args = { 'log', '-i', '-F', '--grep=' .. id }
  if opts and opts.since then
    table.insert(args, '--since=' .. os.date('!%Y-%m-%dT%H:%M:%SZ', opts.since))
  end
  table.insert(args, FORMAT)

  local lines = utils.git(root, args)
  if not lines then return nil, 'git log failed' end

  -- --grep matches the whole message, so it only narrows the walk: a commit
  -- counts only when one of its trailer ids is exactly `id`
  local found = {}
  for _, line in ipairs(lines) do
    local rec = parse_record(line)
    if rec and vim.tbl_contains(rec.ids, id) then table.insert(found, rec) end
  end
  return found
end

return M
