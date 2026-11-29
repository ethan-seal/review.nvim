-- Capture commit + diff snippet at comment-creation time so reviews remain
-- meaningful even if the commit is later rebased away or garbage-collected.
local M = {}

local snapshots = require('review.snapshots')
local utils = require('review.utils')

local SNIPPET_PAD = 3

local function parse_hunks(diff_lines)
  local hunks, current = {}, nil
  for _, line in ipairs(diff_lines) do
    if line:sub(1, 2) == '@@' then
      local s, c = line:match('^@@ %-%d+,?%d* %+(%d+),?(%d*) @@')
      if s then
        local count = (c == '' or c == nil) and 1 or tonumber(c)
        current = { new_start = tonumber(s), new_count = count, lines = { line } }
        table.insert(hunks, current)
      end
    elseif current then
      local first = line:sub(1, 1)
      if first == '+' or first == '-' or first == ' ' or first == '\\' then
        table.insert(current.lines, line)
      end
    end
  end
  return hunks
end

local function find_hunk_for_line(hunks, lnum)
  for _, h in ipairs(hunks) do
    local last = h.new_start + (h.new_count or 1) - 1
    if lnum >= h.new_start and lnum <= last then return h end
  end
  return nil
end

M._parse_hunks = parse_hunks
M._find_hunk_for_line = find_hunk_for_line

-- The lines of the hunk covering `lnum` in a diff, or nil
local function hunk_for(diff, lnum)
  if not diff or #diff == 0 then return nil end
  local h = find_hunk_for_line(parse_hunks(diff), lnum)
  return h and h.lines or nil
end

-- Literal pathspecs so a path with glob characters (app/[id]/page.tsx)
-- matches only itself, not siblings like app/d/page.tsx. Set by env rather
-- than ':(literal)', which a user's GIT_LITERAL_PATHSPECS=1 would take as
-- part of the file name.
local function diff_args(rel, base)
  return { 'diff', '--no-color', '--unified=3', base, '--', rel }, { GIT_LITERAL_PATHSPECS = '1' }
end

-- Snippet from the commenting buffer's `lines` (nil: unreadable), so it
-- always matches the commented lines even when the buffer has unsaved edits.
local function buffer_snippet(lines, start_line, end_line)
  if not lines then return { '<unable to read buffer>' } end
  local from = math.max(1, start_line - SNIPPET_PAD)
  local to = math.min(end_line + SNIPPET_PAD, #lines)
  local snippet = {}
  for i = from, to do
    table.insert(snippet, string.format('%4d  %s', i, lines[i]))
  end
  if #snippet == 0 then table.insert(snippet, '<no content>') end
  return snippet
end

-- Path of `abs` relative to `toplevel`, comparing real paths (git reports a
-- symlink-resolved toplevel). nil when the file is not under it.
local function repo_relative(toplevel, abs)
  local dir = vim.fn.fnamemodify(abs, ':h')
  local real_dir = vim.uv.fs_realpath(dir) or dir
  local real = real_dir .. '/' .. vim.fn.fnamemodify(abs, ':t')
  local prefix = toplevel:gsub('/$', '') .. '/'
  if real:sub(1, #prefix) ~= prefix then return nil end
  return real:sub(#prefix + 1)
end

-- How long one capture may wait for git in all: every git call it makes,
-- the repository lookup on a cache miss included, shares this
local CAPTURE_TIMEOUT_MS = 500

-- `base` with what git found: the commit (or nil) and the diff snippet (or nil)
local function with_git(base, commit, snippet)
  local ctx = vim.deepcopy(base)
  ctx.commit = commit
  ctx.commit_short = commit and commit:sub(1, 8) or nil
  if snippet then ctx.snippet, ctx.snippet_source = snippet, 'diff' end
  return ctx
end

-- Read `bufnr` (nil or 0: the current buffer) once.
-- Returns: bufnr, its lines (nil when invalid), whether it is modified
local function read_buffer(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) then return bufnr, nil, false end
  return bufnr, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), vim.bo[bufnr].modified
end

-- Capture git context for `file` (absolute or cwd-relative) lines
-- start_line..end_line of `lines`, the contents of buffer `bufnr` (nil when
-- unreadable) whose modified flag is `buffer_modified`. git runs in the
-- file's own repo, never nvim's cwd, and all of it within
-- CAPTURE_TIMEOUT_MS. Outside git, without git, or in a repo with no
-- commit, the context has no commit and the buffer snippet.
-- Returns: the context; or nil and `<git step>: <why>` when git failed or
-- ran out of time
local function capture_lines(file, start_line, end_line, bufnr, lines, buffer_modified)
  local deadline = vim.uv.hrtime() + CAPTURE_TIMEOUT_MS * 1e6
  local function left() return math.floor((deadline - vim.uv.hrtime()) / 1e6) end
  local timed_out = string.format('timed out after %g s', CAPTURE_TIMEOUT_MS / 1000)

  local base = {
    snippet = buffer_snippet(lines, start_line, end_line),
    snippet_source = 'buffer',
  }
  if buffer_modified then base.buffer_modified = true end

  local abs = vim.fn.fnamemodify(file, ':p')
  -- A git call timed out with what was left of the limit: name the limit
  local function why_of(err)
    return err and err:match('^timed out after ') and timed_out or err
  end
  local toplevel, transient, why = utils.git_toplevel(abs, math.max(left(), 1))
  if transient then return nil, 'git rev-parse --show-toplevel: ' .. why_of(why) end
  if not toplevel then return base end

  -- Run one git step within what is left of the time limit
  local function step(name, args, env)
    local ms = left()
    if ms <= 0 then return nil, name .. ': ' .. timed_out end
    local lines, err, code = utils.git(toplevel, args, env, ms)
    return lines, err and (name .. ': ' .. why_of(err)), code
  end

  local head, err, code = step('git rev-parse HEAD', { 'rev-parse', '--verify', '--quiet', 'HEAD' })
  if not head then
    -- No commit yet: exit 1, silent; there is nothing to diff against
    if code == 1 and err == 'git rev-parse HEAD: exited with code 1' then return base end
    return nil, err
  end
  local commit = head[1] ~= '' and head[1] or nil

  -- The diff is against the file on disk; with unsaved edits, or in a
  -- diffview/fugitive buffer showing another revision, its line numbers
  -- would not match the commented buffer lines.
  local rel
  if not buffer_modified and not utils.is_special_buffer(bufnr) then
    rel = repo_relative(toplevel, abs)
  end
  local snippet
  if rel then
    local args, env = diff_args(rel, 'HEAD~1')
    local diff, derr, dcode = step('git diff HEAD~1', args, env)
    -- A first commit has no HEAD~1: git exits non-zero, then HEAD is tried
    if not diff and not dcode then return nil, derr end
    snippet = hunk_for(diff, start_line)
    if not snippet then
      args, env = diff_args(rel, 'HEAD')
      diff, derr = step('git diff HEAD', args, env)
      if not diff then return nil, derr end
      snippet = hunk_for(diff, start_line)
    end
  end
  return with_git(base, commit, snippet)
end

-- Capture git context for `file` lines start_line..end_line of buffer
-- `bufnr` (default: current); see capture_lines.
function M.capture(file, start_line, end_line, bufnr)
  local bnr, lines, modified = read_buffer(bufnr)
  return capture_lines(file, start_line, end_line, bnr, lines, modified)
end

-- The commented lines `file` start_line..end_line as buffer `bufnr`
-- (default: current) shows them now: its lines, read once, the range and
-- the git context (see capture_lines) of that same read.
-- Returns: { lines, start_line, end_line, context }; or nil and capture's
-- reason when git failed or ran out of time
function M.selection(file, start_line, end_line, bufnr)
  local bnr, lines, modified = read_buffer(bufnr)
  local ctx, err = capture_lines(file, start_line, end_line, bnr, lines, modified)
  if not ctx then return nil, err end
  return { lines = lines or {}, start_line = start_line, end_line = end_line, context = ctx }
end

-- Lines first..last of `all` (clamped to it), each without a trailing CR,
-- as in a snapshot's canonical form
local function slice(all, first, last)
  local out = {}
  for i = math.max(1, first), math.min(#all, last) do
    table.insert(out, (all[i]:gsub('\r+$', '')))
  end
  return out
end

-- The anchor of a comment on lines start_line..end_line of `bufnr` (default:
-- current): a snapshot of the buffer's content as it is now (unsaved edits
-- included; for a diff buffer, the revision the reviewer saw) and the lines
-- relative to it, with the commented lines (at most ANCHOR_MAX_LINES) and up
-- to ANCHOR_PAD lines either side for a fallback search. If the snapshot
-- can't be saved this warns and the anchor has no sha. `pre`, when given, is
-- { lines, sha }: the buffer's content already read and saved as a snapshot
-- by the caller (anchoring several comments to one content hashes it once).
local ANCHOR_MAX_LINES = 50
local ANCHOR_PAD = 2

-- Store `lines` as a snapshot. Never warns: the caller words a failure.
-- Returns: snap ({ lines, sha }; sha is nil when the snapshot was not
-- stored), err (string, set when sha is nil)
function M.snapshot_lines(lines)
  local sha, err = snapshots.put(lines)
  return { lines = lines, sha = sha }, err
end

-- Read `bufnr` (nil or 0: the current buffer; an invalid one reads as no
-- lines) and store its snapshot. Never warns: the caller words a failure.
-- Returns: as snapshot_lines
function M.snapshot_buffer(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  return M.snapshot_lines(vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) or {})
end

-- The anchor of lines start_line..end_line of `snap` (see snapshot_buffer);
-- a snap without a sha anchors by its lines only.
function M.anchor(start_line, end_line, snap)
  local all = snap.lines

  return {
    sha = snap.sha,
    lnum = start_line,
    end_lnum = end_line,
    lines = slice(all, start_line, math.min(end_line, start_line + ANCHOR_MAX_LINES - 1)),
    before = slice(all, start_line - ANCHOR_PAD, start_line - 1),
    after = slice(all, end_line + 1, end_line + ANCHOR_PAD),
  }
end

return M
