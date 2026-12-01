-- Where the review is stored: the project root, the storage dir and the
-- paths in it (resolve), pinned for the length of a change (with_location).
local M = {}

local config = require('review.config')
local file = require('review.file')
local notify = require('review.notify')
local segment = require('review.store.segment')
local state = require('review.store.state')
local utils = require('review.utils')

-- Where the review lives. Per project, in the project's storage dir: the
-- journal's event segments in
-- `events/`, the flock'ed `journal.lock`
-- (and the mkdir lock dir `lock` where flock is unavailable). See
-- docs/journal.md. The project root is the git toplevel of
-- the global cwd, else the cwd itself (symlinks resolved). Memoized on the
-- cwd and the storage_dir option, so it is a string compare on every store
-- call.
-- This is the review of the cwd. A file in a git worktree has the review of
-- its worktree instead, wherever the cwd is: scope.lua keeps a store on
-- worktree()'s location for each.
--
-- By default a git toplevel's review is in the repo, at
-- <root>/.review/ (in_repo): `events/` and `snapshots/` are
-- tracked, everything else (locks, temp files) is under `local/`, which
-- ignores itself (local/.gitignore is `*`);
-- events/.gitattributes merges segments with git's union driver. No temp
-- file is ever written into events/ or snapshots/ there: they go to
-- local/tmp (loc.tmp, see ensure_tmp), so a crash leaves nothing for
-- `git add -A` to pick up. Outside a git repo the review is in
-- stdpath('data') (stdpath_dir), laid out flat as before.
--
-- Every location has: dir, lock, flock, events, snapshots, and tmp (nil
-- except in the repo: each writer then puts its temp file where it always
-- has).
--
-- With the explicit (deprecated, global) storage_file, the same files sit
-- next to that file, named after it (<file>.events,
-- <file>.journal.lock, <file>.snapshots; <file>.lock is the mkdir lock), so several storage_file
-- values in one directory never share a journal. The path is used as given,
-- not resolved.
--
-- A git that fails or times out is not a "not a repo" answer: the last root
-- git gave for this cwd is used, else the cwd itself with a warning, and the
-- memo is only kept for RETRY_NS, so git is asked again (and the review
-- moves to the real root once it answers; sync sees the changed log).
--
-- This module's state, per store (store/state.lua): resolved, the memo
-- above; good_roots, the last root git gave, per cwd; pinned, see resolve
local st = state.slot('location', function() return { resolved = {}, good_roots = {}, pinned = nil } end)
local RETRY_NS = 5e9

-- Test hook: how long a fallback root is kept before git is asked again
-- (a fallback memoized now is kept no longer than that either)
function M._set_retry_ns(ns)
  RETRY_NS = ns
  utils._set_retry_ns(ns)
  local resolved = st().resolved
  if resolved.retry_at then resolved.retry_at = math.min(resolved.retry_at, state.hrtime() + ns) end
end

-- The project root of `cwd`: its git toplevel, else the cwd itself
-- Returns: root, retryable (true when git failed and the answer is a
-- guess), in_git (the root is a git toplevel: git said so, or the guess is
-- the root git last gave)
local function project_root(cwd)
  local top, transient = utils.git_toplevel(cwd)
  if top then
    st().good_roots[cwd] = top
    -- Warned about again if git fails for this cwd again
    notify.forget('fallback:' .. cwd)
    return top, false, true
  end
  if not transient then return cwd, false, false end
  local good_roots = st().good_roots
  local guess = good_roots[cwd] or cwd
  local in_git = good_roots[cwd] ~= nil
  -- Warned about once per cwd while git keeps failing
  notify.once('fallback:' .. cwd, string.format('git rev-parse failed in %s; using %s.'
    .. ' Comments may be stored under a different directory until git answers', cwd, guess),
    vim.log.levels.WARN)
  return guess, true, in_git
end

-- The stdpath('data') storage dir of project root `root` (a realpath):
-- <data>/review/<basename>-<sha256(root):sub(1, 12)>, the default
-- outside a git repo (and every project's default before reviews moved
-- into the repo)
function M.stdpath_dir(root)
  return vim.fn.stdpath('data') .. '/review/'
    .. vim.fn.fnamemodify(root, ':t') .. '-' .. vim.fn.sha256(root):sub(1, 12)
end

-- The paths of the review in the flat-layout storage dir `dir` (a stdpath
-- dir, or a storage_dir option's), as resolve lays one out
function M.stdpath_location(dir)
  local events, snapshots = dir .. '/events', dir .. '/snapshots'
  return {
    dir = dir,
    lock = dir .. '/lock', flock = dir .. '/journal.lock',
    events = events, snapshots = snapshots, tmp = nil,
  }
end

-- The paths of the in-repo review at `dir` (<root>/.review)
function M.repo_location(dir)
  local l = dir .. '/local'
  return {
    dir = dir, in_repo = true,
    lock = l .. '/lock', flock = l .. '/journal.lock',
    events = dir .. '/events', snapshots = dir .. '/snapshots', tmp = l .. '/tmp',
  }
end

-- The review of the git worktree whose toplevel is `root` (a realpath): the
-- in-repo review of the project root resolve() would give with the cwd in
-- it and no storage option set (scope.lua opens one per worktree)
function M.worktree(root)
  local loc = M.repo_location(root .. '/.review')
  loc.root, loc.per_project = root, true
  return loc
end

-- The local review of the files directly in directory `root` (a realpath)
-- outside any git worktree: its stdpath_dir, whichever cwd Neovim was
-- started in (scope.lua opens one per parent directory)
function M.parent(root)
  local loc = M.stdpath_location(M.stdpath_dir(root))
  loc.root, loc.per_project = root, true
  return loc
end

-- Whether the dir at `loc` already holds a review: any event segment.
-- Structural, not "has comments": a review that was written to and then
-- cleared still counts. The in-repo marker files are not a review.
function M.has_review(loc, fs)
  return #segment.list(loc.events, fs) > 0
end

-- Create `path` holding `str` unless it exists (an existing one is left
-- byte-identical, whatever it holds), its temp file in `tmp_dir`, through
-- `fs` (default file.disk)
-- Returns: ok, err
local function seed(path, str, tmp_dir, fs)
  local tmp = tmp_dir .. '/' .. vim.fn.fnamemodify(path, ':t') .. '.tmp.' .. state.pid()
  local res, err = segment.create_file(path, str, 420, tmp, fs)
  if res == 'created' or res == 'exists' then return true, nil end
  return false, err
end

-- Make the in-repo review's local/tmp (seeding local/.gitignore first, so
-- nothing under local/ is ever untracked-but-visible) and return it; nil
-- for every other location, whose writers put temp files where they always
-- have. Through `fs` (default file.disk).
-- Returns: the tmp dir or nil, err
function M.ensure_tmp(loc, fs)
  if not loc.in_repo then return nil, nil end
  if not segment.ensure_dir(loc.tmp, fs) then return nil, 'Could not create ' .. loc.tmp end
  local ok, err = seed(loc.dir .. '/local/.gitignore', '*\n', loc.tmp, fs)
  if not ok then return nil, err end
  return loc.tmp, nil
end

-- Seed the in-repo review's marker files: local/.gitignore (via
-- ensure_tmp) and events/.gitattributes. Existing ones are left alone.
-- Nothing for other locations. Through `fs` (default file.disk).
-- Returns: ok, err
function M.seed_markers(loc, fs)
  if not loc.in_repo then return true, nil end
  local _, terr = M.ensure_tmp(loc, fs)
  if terr then return false, terr end
  if not segment.ensure_dir(loc.events, fs) then return false, 'Could not create ' .. loc.events end
  return seed(loc.events .. '/.gitattributes', M.GITATTRIBUTES, loc.tmp, fs)
end

-- events/.gitattributes of an in-repo review: segments are only ever
-- appended to, so two branches' appends merge as the union of their lines
M.GITATTRIBUTES = '*.jsonl merge=union\n'

-- Returns the location a change (mutate) pinned (st().pinned): every
-- resolve() during the change returns it, so a fallback root's retry window
-- expiring mid-change can't send the change's syncs (and what they call) to
-- another project
function M.resolve()
  local s = st()
  if s.pinned then return s.pinned end
  local explicit = config.options.storage_file
  if explicit ~= nil then
    return {
      dir = vim.fn.fnamemodify(explicit, ':h'),
      lock = explicit .. '.lock',
      flock = explicit .. '.journal.lock',
      events = explicit .. '.events',
      snapshots = explicit .. '.snapshots', tmp = nil,
    }
  end
  local cwd = vim.fn.getcwd(-1, -1)
  local opt = config.options.storage_dir
  local resolved = s.resolved
  if resolved.cwd == cwd and resolved.opt == opt
      and (not resolved.retry_at or state.hrtime() < resolved.retry_at) then
    return resolved
  end

  local top, retry, in_git = project_root(cwd)
  local root = utils.realpath(top)
  local dir
  -- A fixed string dir is one review shared by every project
  local shared = nil
  if type(opt) == 'function' then
    dir = opt(root)
  elseif type(opt) == 'string' and opt ~= '' then
    dir, shared = opt, true
  end
  -- The default dir is this root's alone (keyed on its realpath), so its
  -- records may name files relative to the root (see record.relativize)
  -- (in the repo when it is a git toplevel, else stdpath_dir)
  local per_project, in_repo = nil, false
  if type(dir) ~= 'string' or dir == '' then
    per_project = true
    if in_git then
      dir, in_repo = root .. '/.review', true
    else
      dir = M.stdpath_dir(root)
    end
  end
  -- ~ and $VARS are expanded; the result is absolute, without a trailing slash
  dir = (vim.fn.fnamemodify(vim.fs.normalize(dir), ':p'):gsub('(.)/+$', '%1'))
  resolved = in_repo and M.repo_location(dir) or M.stdpath_location(dir)
  s.resolved = resolved
  resolved.cwd, resolved.opt, resolved.root = cwd, opt, root
  resolved.shared, resolved.per_project = shared, per_project
  resolved.retry_at = retry and state.hrtime() + RETRY_NS or nil
  return resolved
end

-- The absolute path git is asked about: relative to the root when `file` is
-- relative, and the file's identity (utils.path_key: symlinks resolved, as
-- scope.lua routes it) when it exists; else with the symlinks of its
-- directory resolved (the root is a realpath, so a repo opened through a
-- symlink still matches)
local function absolute(file, root)
  local abs = file:sub(1, 1) == '/' and file or (root .. '/' .. file)
  abs = vim.fn.fnamemodify(abs, ':p')
  local key, resolved = utils.resolved_key(abs)
  if resolved then return key end
  local dir = vim.uv.fs_realpath(vim.fn.fnamemodify(abs, ':h'))
  return dir and (dir:gsub('/+$', '') .. '/' .. vim.fn.fnamemodify(abs, ':t')) or abs
end

-- Whether a snapshot of `file` may be committed with the review that
-- resolve() gives: a review in the repo is tracked, and holds a copy of every
-- file commented on, so it must not hold a file git ignores or one outside the
-- repo. A review not in the repo is always fine. Asks git every time (the
-- user's own environment and config, so their global excludes count), and
-- fails closed.
-- Returns: true; or false, the case ('ignored', 'outside' or 'error') and for
-- 'error' git's error text
function M.committable(file)
  local loc = M.resolve()
  if not loc.in_repo then return true end
  if not utils.is_under(absolute(file, loc.root), loc.root) then return false, 'outside' end
  local out, why, code = utils.git(loc.root, { 'check-ignore', '-q', '--', absolute(file, loc.root) },
    nil, 1000)
  if out then return false, 'ignored' end
  if code == 1 then return true end
  return false, 'error', why
end

-- The text after the verb of a warning for a refused `file` (see
-- committable): `<rel path>: <reason>`
function M.why_not(file, case, err)
  local root = M.resolve().root
  local abs = absolute(file, root)
  local rel = abs:sub(1, #root + 1) == root .. '/' and abs:sub(#root + 2) or abs
  local reason
  if case == 'ignored' then
    reason = 'git ignores it, and its snapshot would be committed in .review/snapshots'
  elseif case == 'outside' then
    reason = 'it is outside the repo, and its snapshot would be committed in .review/snapshots'
  else
    reason = 'git could not check it: ' .. tostring(err)
  end
  return rel .. ': ' .. reason
end

-- The warning for a refused `file` (see committable), also what store.add
-- returns
function M.refusal(file, case, err)
  return 'review: not adding a comment on ' .. M.why_not(file, case, err)
end

-- Call fn(loc, ...) with the location resolved once and pinned (see
-- pinned), so everything it does (snapshots.put, syncs, a change) uses that
-- location even if a fallback root's retry window expires meanwhile. Nests;
-- the previous pin is restored even if fn errors.
-- Returns: what fn returns
function M.with_location(fn, ...)
  local loc = state.review()
  local s = st()
  local prev = s.pinned
  s.pinned = loc
  local res = vim.F.pack_len(pcall(fn, loc, ...))
  s.pinned = prev
  if not res[1] then error(res[2], 0) end
  return unpack(res, 2, res.n)
end

-- Create the directory of path if it is missing, through `fs` (default
-- file.disk).
-- Returns: ok (boolean), err (string or nil)
function M.mkdir_for(path, fs)
  return segment.ensure_dir(vim.fn.fnamemodify(path, ':h'), fs)
end

-- The bytes of the file at `path`, read through `fs` (default file.disk),
-- or nil
function M.read_bytes(path, fs)
  local snap = file.read(path, nil, nil, fs)
  return snap and snap.data or nil
end

return M
