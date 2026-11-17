-- Tests for the fix lookup (fixes.lua): the commits whose Review-Comment
-- trailers name a comment
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning fix lookup tests...')

test_helper.setup_test_environment()
local config = require('quickfix-review.config')
local store = require('quickfix-review.store')
local utils = require('quickfix-review.utils')
local fixes = require('quickfix-review.fixes')

local original_cwd = vim.fn.getcwd(-1, -1)
local original_file = config.options.storage_file

local A = '3f9a1c0e5b7d2a48'
local B = '9c2e77a01b4d6f13'
local C = '0123456789abcdef'

-- Each commit gets its own committer date, one second after the last, so
-- an amend or a rebase always makes a new sha
local clock = 1700000000

-- Run git in `dir` hermetically: no global or system config, a fixed
-- identity, no signing. Returns the vim.system result.
local function git_in(dir, ...)
  clock = clock + 1
  local date = clock .. ' +0000'
  local cmd = { 'git', '-C', dir, '-c', 'commit.gpgsign=false', '-c', 'init.defaultBranch=main', ... }
  return vim.system(cmd, { text = true, env = {
    GIT_CONFIG_GLOBAL = '/dev/null', GIT_CONFIG_NOSYSTEM = '1',
    GIT_AUTHOR_NAME = 't', GIT_AUTHOR_EMAIL = 't@t', GIT_AUTHOR_DATE = date,
    GIT_COMMITTER_NAME = 't', GIT_COMMITTER_EMAIL = 't@t', GIT_COMMITTER_DATE = date,
  } }):wait()
end

-- git in `dir`, which must succeed; returns its stdout without the newline
local function git(dir, ...)
  local r = git_in(dir, ...)
  assert.equals(r.code, 0, 'git ' .. table.concat({ ... }, ' ') .. ': ' .. tostring(r.stderr))
  return vim.trim(r.stdout)
end

-- An empty commit with message `msg` in `dir`; returns its sha
local function commit(dir, msg)
  git(dir, 'commit', '-q', '--allow-empty', '-m', msg)
  return git(dir, 'rev-parse', 'HEAD')
end

-- A temp git repo with one base commit; returns its real path
local function make_repo()
  local dir = vim.fn.tempname() .. '-fixes'
  vim.fn.mkdir(dir, 'p')
  git(dir, 'init', '-q')
  commit(dir, 'base')
  return vim.uv.fs_realpath(dir)
end

local function cd(dir)
  vim.cmd('cd ' .. vim.fn.fnameescape(dir))
end

-- Run fn(repo) with the per-project review of a fresh repo (cwd in it, no
-- storage_file), so store.root() is the repo; restores both afterwards
local function fixes_test(name, fn, dir)
  assert.run_test(name, function()
    local repo = dir and dir() or make_repo()
    config.options.storage_file = nil
    cd(repo)
    local ok, err = pcall(fn, repo)
    cd(original_cwd)
    config.options.storage_file = original_file
    if not ok then error(err, 0) end
  end)
end

-- The shas of a commits() result
local function shas(list)
  return vim.tbl_map(function(c) return c.sha end, list)
end

-- Assert commits(id) is exactly the one commit `sha`, with these ids
local function finds_one(id, sha, ids, subject)
  local list, err = fixes.commits(id)
  assert.equals(err, nil, 'no error for ' .. id)
  assert.length(list, 1, 'one commit for ' .. id)
  assert.equals(list[1].sha, sha, 'sha for ' .. id)
  assert.equals(list[1].subject, subject, 'subject for ' .. id)
  assert.equals(vim.inspect(list[1].ids), vim.inspect(ids), 'ids for ' .. id)
end

fixes_test('two Review-Comment lines: found by each id, with both ids', function(repo)
  assert.equals(store.root(), repo, 'root is the repo')
  local sha = commit(repo, 'Fix two\n\nReview-Comment: ' .. A .. '\nReview-Comment: ' .. B)
  finds_one(A, sha, { A, B }, 'Fix two')
  finds_one(B, sha, { A, B }, 'Fix two')
end)

fixes_test('ids separated by a comma and a space on one line', function(repo)
  local sha = commit(repo, 'Fix comma\n\nReview-Comment: ' .. A .. ', ' .. B)
  finds_one(A, sha, { A, B }, 'Fix comma')
  finds_one(B, sha, { A, B }, 'Fix comma')
end)

fixes_test('ids separated by mixed commas and whitespace', function(repo)
  local sha = commit(repo, 'Fix mixed\n\nReview-Comment: ' .. A .. ',' .. B .. ' ,  ' .. C)
  finds_one(A, sha, { A, B, C }, 'Fix mixed')
  finds_one(B, sha, { A, B, C }, 'Fix mixed')
  finds_one(C, sha, { A, B, C }, 'Fix mixed')
end)

fixes_test('a lowercase review-comment key', function(repo)
  local sha = commit(repo, 'Fix lower\n\nreview-comment: ' .. A)
  finds_one(A, sha, { A }, 'Fix lower')
end)

fixes_test('two fix commits naming one id: both, newest first', function(repo)
  local first = commit(repo, 'First fix\n\nReview-Comment: ' .. A)
  commit(repo, 'Unrelated')
  local second = commit(repo, 'Second fix\n\nReview-Comment: ' .. B .. '\nReview-Comment: ' .. A)
  local list = fixes.commits(A)
  assert.equals(vim.inspect(shas(list)), vim.inspect({ second, first }), 'newest first')
  assert.equals(vim.inspect(list[1].ids), vim.inspect({ B, A }), 'ids of the second')
end)

fixes_test('an id mentioned only in the subject or body is not a fix', function(repo)
  commit(repo, 'Mention ' .. A .. ' in the subject')
  commit(repo, 'Body mention\n\nThis is about comment ' .. A .. ' but names no trailer.')
  commit(repo, 'Other trailer\n\nSee: ' .. A .. '\nReview-Comment: ' .. B)
  local list, err = fixes.commits(A)
  assert.equals(err, nil, 'no error')
  assert.length(list, 0, 'no fix commits')
end)

fixes_test('a commit naming a longer id that starts with the id is not a fix', function(repo)
  commit(repo, 'Longer id\n\nReview-Comment: ' .. A .. 'ff')
  local list = fixes.commits(A)
  assert.length(list, 0, 'no fix commits')
  local short = fixes.commits(A:sub(1, 8))
  assert.length(short, 0, 'no fix commits for a prefix of A')
end)

fixes_test('after an amend the new commit is returned, not the old one', function(repo)
  local old = commit(repo, 'Fix\n\nReview-Comment: ' .. A)
  git(repo, 'commit', '-q', '--amend', '--allow-empty', '-m', 'Fix, amended\n\nReview-Comment: ' .. A)
  local new = git(repo, 'rev-parse', 'HEAD')
  assert.not_equals(new, old, 'amend made a new sha')
  assert.equals(vim.inspect(shas(fixes.commits(A))), vim.inspect({ new }), 'only the amended commit')
end)

fixes_test('after a rebase the new commit is returned, not the old one', function(repo)
  git(repo, 'checkout', '-q', '-b', 'other')
  commit(repo, 'On other')
  git(repo, 'checkout', '-q', 'main')
  local old = commit(repo, 'Fix\n\nReview-Comment: ' .. A)
  assert.equals(vim.inspect(shas(fixes.commits(A))), vim.inspect({ old }), 'found before the rebase')
  git(repo, 'rebase', '-q', 'other')
  local new = git(repo, 'rev-parse', 'HEAD')
  assert.not_equals(new, old, 'rebase made a new sha')
  assert.equals(vim.inspect(shas(fixes.commits(A))), vim.inspect({ new }), 'only the rebased commit')
end)

fixes_test('outside any git repo the lookup fails with git log failed', function(dir)
  local root = store.root()
  assert.truthy(root, 'the review has a root')
  assert.equals(root, dir, 'root is the plain dir')
  assert.equals(utils.git_toplevel(root), nil, 'root is outside git')
  local list, err = fixes.commits(A)
  assert.equals(list, nil, 'no list')
  assert.equals(err, 'git log failed', 'error')
end, function()
  local dir = vim.fn.tempname() .. '-nofixes'
  vim.fn.mkdir(dir, 'p')
  return vim.uv.fs_realpath(dir)
end)

cd(original_cwd)
config.options.storage_file = original_file
test_helper.cleanup_test_environment()

return assert
