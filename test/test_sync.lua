-- Tests for multi-instance sync: another Neovim appends to the same event
-- log, and this one picks the change up on FocusGained, BufEnter, CursorHold
-- and before any change, redrawing the list view and signs only when the
-- review changed
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local utils = require('quickfix-review.utils')

print('\nRunning multi-instance sync tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file([[
line 1
line 2
line 3
line 4
line 5
]])
local abs = vim.fn.fnamemodify(test_file, ':p')
local file_buf = vim.api.nvim_get_current_buf()
local log_file = test_helper.segment_path(1)

local function reset()
  vim.cmd('silent! cclose')
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  qf.clear_review()
  vim.api.nvim_set_current_buf(file_buf)
end

-- Run `code` in another headless Neovim on the same review, with `store`
-- bound to its store
local function other(code)
  local result = vim.system({
    vim.v.progpath, '--headless', '--clean',
    '--cmd', 'set rtp^=' .. test_helper.root,
    '-c', string.format('lua require("quickfix-review").setup({ storage_file = %q }); '
      .. 'local store = require("quickfix-review.store"); %s', test_helper.storage_file, code),
    '-c', 'qall!',
  }):wait(30000)
  assert.equals(result.code, 0, 'other Neovim exits cleanly: ' .. tostring(result.stderr))
end

local function other_add(lnum, body)
  other(string.format('assert(store.add({ filename = %q, lnum = %d, kind = "note", body = %q }))',
    abs, lnum, body or 'from the other one'))
end

local function has_sign_on_line(lnum)
  return #vim.api.nvim_buf_get_extmarks(file_buf, utils.get_ns_id(), { lnum - 1, 0 }, { lnum - 1, -1 }, {}) > 0
end

-- Run fn with print and vim.notify recorded; returns printed lines, notify calls
local function capture(fn)
  local printed, notified = {}, {}
  local orig_print, orig_notify = print, vim.notify
  print = function(...) table.insert(printed, table.concat(vim.tbl_map(tostring, { ... }), ' ')) end
  vim.notify = function(msg, level) table.insert(notified, { msg = msg, level = level }) end
  local ok, err = pcall(fn)
  print, vim.notify = orig_print, orig_notify
  if not ok then error(err, 0) end
  return printed, notified
end

local function view_tick(id)
  return vim.fn.getqflist({ id = id, changedtick = 0 }).changedtick
end

assert.run_test('a comment added by another Neovim shows on the next BufEnter', function()
  reset()
  assert.length(qf.comments(), 0, 'empty to start')
  qf.show_list()
  local view = vim.fn.getqflist({ id = 0 }).id

  other_add(2)
  assert.falsy(has_sign_on_line(2), 'not seen before any trigger')

  vim.api.nvim_exec_autocmds('BufEnter', { buffer = file_buf })
  assert.truthy(has_sign_on_line(2), 'sign drawn after BufEnter')
  -- The list is refilled after the enter (a quickfix jump may be under way)
  vim.wait(100, function() return #vim.fn.getqflist({ id = view, items = 0 }).items > 0 end)
  local items = vim.fn.getqflist({ id = view, items = 0 }).items
  assert.length(items, 1, 'list view refreshed')
  assert.equals(items[1].lnum, 2, 'at its line')
  assert.equals(vim.fn.getqflist({ id = 0 }).id, view, 'the view is still the current list')
  reset()
end)

assert.run_test('DirChanged from autochdir refills the list after the event, :cd at once', function()
  reset()
  qf.show_list()
  local view = vim.fn.getqflist({ id = 0 }).id

  -- 'autochdir' fires inside a quickfix jump: the refill waits
  other_add(2)
  local tick = view_tick(view)
  vim.api.nvim_exec_autocmds('DirChanged', { pattern = 'auto' })
  assert.truthy(has_sign_on_line(2), 'auto: sign drawn at once')
  assert.equals(view_tick(view), tick, 'auto: list not refilled during the event')
  vim.wait(100, function() return #vim.fn.getqflist({ id = view, items = 0 }).items > 0 end)
  assert.length(vim.fn.getqflist({ id = view, items = 0 }).items, 1, 'auto: list refilled after')

  -- :cd refills straight away
  other_add(4)
  vim.api.nvim_exec_autocmds('DirChanged', { pattern = 'global' })
  assert.length(vim.fn.getqflist({ id = view, items = 0 }).items, 2, 'global: list refilled at once')
  reset()
end)

assert.run_test('FocusGained and CursorHold pick up another Neovim\'s change', function()
  for _, event in ipairs({ 'FocusGained', 'CursorHold' }) do
    reset()
    assert.length(qf.comments(), 0, event .. ': empty to start')
    other_add(3)
    assert.falsy(has_sign_on_line(3), event .. ': not seen before the event')
    vim.api.nvim_exec_autocmds(event, {})
    assert.truthy(has_sign_on_line(3), event .. ': sign drawn')
  end
  reset()
end)

assert.run_test('dd in the picker on a comment another Neovim deleted is a no-op', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  local id = qf.comments()[1].id
  test_helper.with_telescope(function(state)
    qf.pick()
    local p = state.picker
    assert.equals(p:selected_id(), id, 'its row selected')

    other(string.format('assert(store.remove(%q) == 1)', id))
    local printed, notified = capture(function() p:press('dd') end)
    assert.truthy(vim.tbl_contains(printed, 'Comment no longer exists'), 'says so: ' .. vim.inspect(printed))
    assert.length(notified, 0, 'no error or warning')
    assert.length(test_helper.log_ops(log_file, 'delete'), 1, 'only the other one\'s delete is logged')
    assert.truthy(p:is_open(), 'picker still open')
    assert.length(p:ids(), 0, 'the picker no longer lists it')
  end)
  reset()
end)

assert.run_test(':ReviewEdit on a comment another Neovim deleted says so and logs nothing', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local id = qf.comments()[1].id
  qf.edit_comment()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local is_editor = vim.api.nvim_buf_get_name(buf) == 'quickfix-review://edit/' .. id
  -- Deleted elsewhere while the editor float is open
  local ok, printed, notified = pcall(capture, function()
    assert.truthy(is_editor, 'editor float opened')
    other(string.format('assert(store.remove(%q) == 1)', id))
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'too late' })
    vim.api.nvim_feedkeys(vim.keycode('<CR>'), 'x', false)
  end)
  local still_open = vim.api.nvim_win_is_valid(win)
  if is_editor and still_open then pcall(vim.api.nvim_win_close, win, true) end
  if not ok then error(printed, 0) end
  assert.truthy(vim.tbl_contains(printed, 'Comment no longer exists'), 'says so: ' .. vim.inspect(printed))
  assert.falsy(still_open, 'editor float closed')
  assert.length(notified, 0, 'no error or warning')
  assert.length(test_helper.log_ops(log_file, 'update'), 0, 'no update logged')
  reset()
end)

assert.run_test(':ReviewDelete on a comment another Neovim deleted is a no-op', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local id = qf.comments()[1].id

  other(string.format('assert(store.remove(%q) == 1)', id))
  local printed, notified = capture(function() qf.delete_comment() end)
  assert.truthy(printed[1] and printed[1]:match('^No comments found'), 'says so: ' .. vim.inspect(printed))
  assert.length(notified, 0, 'no error or warning')
  assert.length(test_helper.log_ops(log_file, 'delete'), 1, 'only the other one\'s delete is logged')
  assert.falsy(has_sign_on_line(2), 'its sign is gone')
  reset()
end)

assert.run_test('a sync that finds nothing new opens only the next segment and the active one', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  qf.comments()
  local events_dir = test_helper.events_path()
  local opens = {}
  local orig = vim.uv.fs_open
  vim.uv.fs_open = function(path, ...)
    if type(path) == 'string' and path:sub(1, #events_dir) == events_dir then table.insert(opens, path) end
    return orig(path, ...)
  end
  local ok, err = pcall(qf.comments)
  vim.uv.fs_open = orig
  if not ok then error(err, 0) end
  assert.length(opens, 2, 'two opens: ' .. table.concat(opens, ', '))
  assert.equals(opens[1], test_helper.segment_path(2), 'of the next segment, which would seal the active one')
  assert.equals(opens[2], log_file, 'and of the active segment, from just before the read position')
  reset()
end)

assert.run_test('a sync that finds nothing new does not rebuild the list view', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  qf.show_list()
  local view = vim.fn.getqflist({ id = 0 }).id
  local tick = view_tick(view)
  for _, event in ipairs({ 'FocusGained', 'CursorHold', 'BufEnter' }) do
    vim.api.nvim_exec_autocmds(event, { buffer = event == 'BufEnter' and file_buf or nil })
  end
  qf.comments()
  assert.equals(view_tick(view), tick, 'changedtick unchanged')
  assert.equals(vim.fn.getqflist({ id = 0 }).id, view, 'same list')
  reset()
end)

assert.run_test('a synced change keeps the selected entry and opens no window', function()
  reset()
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE')
  vim.fn.cursor(4, 1)
  qf.add_comment('NOTE')
  qf.show_list()
  local view = vim.fn.getqflist({ id = 0 }).id
  vim.fn.setqflist({}, 'a', { id = view, idx = 2 })
  local selected = vim.fn.getqflist({ id = view, idx = 0, items = 0 })
  local selected_id = selected.items[selected.idx].user_data.id
  local win = vim.api.nvim_get_current_win()
  local wins = #vim.api.nvim_list_wins()

  -- Added before both: the selected comment moves to the third row
  other_add(1)
  vim.api.nvim_exec_autocmds('CursorHold', {})
  local after = vim.fn.getqflist({ id = view, idx = 0, items = 0 })
  assert.length(after.items, 3, 'refreshed')
  assert.equals(after.items[after.idx].user_data.id, selected_id, 'the same comment is selected')
  assert.equals(vim.api.nvim_get_current_win(), win, 'focus kept')
  assert.equals(#vim.api.nvim_list_wins(), wins, 'no window opened')
  reset()
end)

assert.run_test('sealing by another Neovim leaves comments, signs and trash as they were', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE')
  vim.fn.cursor(5, 1)
  qf.add_comment('NOTE')
  qf.delete_comment({ 3, 3 })
  local store = require('quickfix-review.store')
  local before = vim.tbl_map(function(c) return c.id end, qf.comments())
  local trashed = vim.tbl_keys(store.trash())
  local ino = vim.uv.fs_stat(log_file).ino

  -- The other one seals with its tiny limit, on a change that changes
  -- nothing here (an edit to the same body is not logged, so edit to
  -- another and back): each change seals the segment it lands in
  local seal = 'require("quickfix-review.config").options.segment_max_bytes = 1; '
  other(seal .. string.format('assert(store.edit(%q, "tmp") == "edited")', before[1]))
  other(seal .. string.format('assert(store.edit(%q, "Test comment") == "edited")', before[1]))
  assert.truthy(vim.uv.fs_stat(test_helper.segment_path(3)) ~= nil, 'sealed twice')
  assert.equals(vim.uv.fs_stat(log_file).ino, ino, 'segment 1 is the same file')

  local _, notified = capture(function() vim.api.nvim_exec_autocmds('CursorHold', {}) end)
  local errors = vim.tbl_filter(function(n) return n.level == vim.log.levels.ERROR end, notified)
  assert.length(errors, 0, 'no error: ' .. vim.inspect(notified))
  local after = vim.tbl_map(function(c) return c.id end, qf.comments())
  assert.equals(table.concat(after, ','), table.concat(before, ','), 'same comments')
  assert.equals(qf.comments()[1].body, 'Test comment', 'the latest body')
  assert.truthy(has_sign_on_line(1) and has_sign_on_line(5), 'signs kept')
  assert.falsy(has_sign_on_line(3), 'the deleted one has none')
  assert.truthy(vim.deep_equal(vim.tbl_keys(store.trash()), trashed), 'same trash')
  reset()
end)

assert.run_test('moving on after a rewrite more than 256 bytes back loads the review again, with the new comments', function()
  reset()
  local store = require('quickfix-review.store')
  local long = string.rep('x', 300)
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = long }), 'added a long one')
  local fh = io.open(log_file, 'rb')
  assert.truthy(fh, 'opened segment 1')
  local data = fh:read('*a')
  fh:close()
  local at = data:find('"body":"one"', 1, true)
  assert.truthy(at and #data - at > 256, 'precondition: "one" is more than 256 bytes before the end')
  -- git rewrites the segment being written in place, far back
  local fd = vim.uv.fs_open(log_file, 'r+', 438)
  assert.truthy(fd, 'opened for writing')
  assert.equals(vim.uv.fs_write(fd, '"body":"ONE"', at - 1), 12, 'rewritten in place')
  vim.uv.fs_close(fd)

  -- Another Neovim adds a comment and seals: 000002.jsonl appears
  local seal = 'require("quickfix-review.config").options.segment_max_bytes = 1; '
  other(seal .. string.format('assert(store.add({ filename = %q, lnum = 3, kind = "note", body = "three" }))', abs))
  assert.truthy(vim.uv.fs_stat(test_helper.segment_path(2)) ~= nil, '000002.jsonl written')

  local migrate = require('quickfix-review.store.migrate')
  local original = migrate.open
  local reloads = 0
  migrate.open = function(...)
    reloads = reloads + 1
    return original(...)
  end
  local ok, err = pcall(vim.api.nvim_exec_autocmds, 'CursorHold', {})
  migrate.open = original
  if not ok then error(err, 0) end
  assert.truthy(reloads > 0, 'the review was loaded again')
  local bodies = vim.tbl_map(function(c) return c.body end, qf.comments())
  assert.equals(table.concat(bodies, ','), 'ONE,' .. long .. ',three', 'the rewritten comments show')
  reset()
end)

assert.run_test('a journal replaced by another one (a new segment 1) is loaded from the start', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  assert.length(qf.comments(), 1, 'one comment')
  local ino = vim.uv.fs_stat(log_file).ino

  -- Another journal (as if the review's files were restored from elsewhere):
  -- a new file, so a new inode
  local log = require('quickfix-review.log')
  local lines = { vim.json.encode(log.segment_header(log.new_journal_id(), 1)) }
  for i = 1, 3 do
    table.insert(lines, vim.json.encode(log.event('add', { comment = {
      id = string.format('%016x', i), kind = 'issue', filename = abs, lnum = i + 1, body = 'replaced ' .. i,
      created_at = os.time(),
    } })))
  end
  local tmp = log_file .. '.new'
  vim.fn.writefile(lines, tmp)
  assert.truthy(vim.uv.fs_rename(tmp, log_file), 'replaced')
  assert.not_equals(vim.uv.fs_stat(log_file).ino, ino, 'another inode')

  vim.api.nvim_exec_autocmds('CursorHold', {})
  local list = qf.comments()
  assert.length(list, 3, 'only the new journal\'s comments')
  assert.equals(list[1].body, 'replaced 1', 'from the new journal')
  assert.falsy(has_sign_on_line(1), 'the old comment\'s sign is gone')
  reset()
end)

local FIVE = { 'line 1', 'line 2', 'line 3', 'line 4', 'line 5' }

local function outdated_sign_on_line(lnum)
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(file_buf, utils.get_ns_id(),
      { lnum - 1, 0 }, { lnum - 1, -1 }, { details = true })) do
    if m[4].sign_hl_group == utils.OUTDATED_HL then return true end
  end
  return false
end

-- The other Neovim opens the test file and re-anchors the comment on line 2
local function other_reanchor()
  other(string.format('vim.cmd("edit " .. vim.fn.fnameescape(%q)); vim.fn.cursor(2, 1); '
    .. 'require("quickfix-review").reanchor(); '
    .. 'assert(store.pos(store.all()[1]).state == "current", "re-anchored there")', abs))
end

assert.run_test('an anchor update from another Neovim clears the outdated state here', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local lines = vim.deepcopy(FIVE)
  lines[2] = 'line 2 rewritten'
  local ok, err = pcall(function()
    vim.fn.writefile(lines, abs)
    vim.cmd('silent edit!')
    assert.equals(require('quickfix-review.store').pos(qf.comments()[1]).state, 'outdated', 'outdated first')
    assert.truthy(outdated_sign_on_line(2), 'outdated sign first')

    other_reanchor()
    vim.api.nvim_exec_autocmds('CursorHold', {})
    local c = qf.comments()[1]
    assert.equals(c.anchor.lnum, 2, 'synced anchor')
    assert.equals(require('quickfix-review.store').pos(c).state, 'current', 'current after the sync')
    assert.truthy(has_sign_on_line(2), 'sign on line 2')
    assert.falsy(outdated_sign_on_line(2), 'sign no longer outdated')
  end)
  vim.fn.writefile(FIVE, abs)
  vim.api.nvim_set_current_buf(file_buf)
  vim.cmd('silent edit!')
  reset()
  if not ok then error(err, 0) end
end)

assert.run_test('an anchor update from another Neovim clears the outdated state of an unloaded file', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local store = require('quickfix-review.store')
  local lines = vim.deepcopy(FIVE)
  lines[2] = 'line 2 rewritten'
  -- Named, so :edit below doesn't reuse it for the file
  local scratch = vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_name(scratch, 'sync-scratch')
  local ok, err = pcall(function()
    vim.api.nvim_set_current_buf(scratch)
    vim.cmd('bwipeout ' .. file_buf)
    vim.fn.writefile(lines, abs)
    -- Relocated from disk: caches the outdated pos for this file's content
    assert.equals(store.pos(qf.comments()[1]).state, 'outdated', 'outdated from disk first')

    other_reanchor()
    vim.api.nvim_exec_autocmds('CursorHold', {})
    local c = qf.comments()[1]
    assert.equals(store.pos(c).state, 'current', 'current from disk after the sync')
    assert.equals((store.range(c)), 2, 'line 2')
  end)
  vim.fn.writefile(FIVE, abs)
  vim.cmd('edit ' .. vim.fn.fnameescape(abs))
  file_buf = vim.api.nvim_get_current_buf()
  vim.cmd('bwipeout! ' .. scratch)
  reset()
  if not ok then error(err, 0) end
end)

assert.run_test('two BufEnters 50 ms apart read the journal once; FocusGained still reads', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  qf.comments()
  local events_dir = test_helper.events_path()
  local opens = {}
  local orig = vim.uv.fs_open
  vim.uv.fs_open = function(path, ...)
    if type(path) == 'string' and path:sub(1, #events_dir) == events_dir then table.insert(opens, path) end
    return orig(path, ...)
  end
  local ok, err = pcall(function()
    vim.api.nvim_exec_autocmds('BufEnter', { buffer = file_buf })
    vim.wait(50)
    vim.api.nvim_exec_autocmds('BufEnter', { buffer = file_buf })
    assert.length(opens, 2, 'one sync (the next segment and the active one): ' .. table.concat(opens, ', '))
    vim.api.nvim_exec_autocmds('FocusGained', {})
    assert.length(opens, 4, 'FocusGained is not debounced: ' .. table.concat(opens, ', '))
  end)
  vim.uv.fs_open = orig
  if not ok then error(err, 0) end
  reset()
end)

-- Reviews written while an add logged its git context by a later update
-- (an add with the buffer snippet, then an update setting `context`) still
-- load with that context
assert.run_test('an add followed by an update of its context replays with the context', function()
  reset()
  other(string.format('assert(store.add({ filename = %q, lnum = 2, kind = "note", body = "two-step", '
    .. 'context = { snippet = { "   2  line 2" }, snippet_source = "buffer" } }))', abs))
  local add = test_helper.log_ops(log_file, 'add')[1]
  assert.truthy(add, 'the add is logged')
  assert.equals(add.comment.context and add.comment.context.snippet_source, 'buffer',
    'the add holds its buffer snippet')
  local ctx = { commit = string.rep('a', 40), commit_short = string.rep('a', 8),
    snippet = { '@@ -2 +2 @@', '-b', '+changed' }, snippet_source = 'diff' }
  local f = io.open(log_file, 'a')
  assert.truthy(f, 'the segment opens for append')
  f:write(vim.json.encode({ op = 'update', eid = 'old-writer-1', ts = os.time() * 1000,
    id = add.comment.id, set = { context = ctx },
    prev = { context = { snippet = { '   2  line 2' }, snippet_source = 'buffer' } } }) .. '\n')
  f:close()
  vim.api.nvim_exec_autocmds('FocusGained', {})
  local c = qf.comments()[1]
  assert.truthy(c, 'the comment loads')
  assert.equals(c.context.commit, ctx.commit, 'with the commit')
  assert.equals(c.context.snippet_source, 'diff', 'and the diff snippet')
  assert.truthy(vim.deep_equal(c.context.snippet, ctx.snippet), 'which replaced the buffer snippet')
  reset()
end)

-- A repo with file.txt whose line 2 changed: committed twice (commits 2,
-- the default: HEAD~1 exists and its diff has a hunk at line 2), committed
-- once and changed on disk (1), or never committed (0). Returns its dir and
-- the file's path
local function repo_file(commits)
  commits = commits or 2
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local function git(...)
    local r = vim.system(vim.list_extend({ 'git', '-C', dir, '-c', 'user.name=T', '-c', 'user.email=t@x',
      '-c', 'commit.gpgsign=false' }, { ... }), { text = true }):wait()
    assert.equals(r.code, 0, 'git ' .. table.concat({ ... }, ' ') .. ': ' .. tostring(r.stderr))
  end
  git('init', '-q')
  vim.fn.writefile({ 'a', 'b', 'c' }, dir .. '/file.txt')
  if commits >= 1 then
    git('add', 'file.txt')
    git('commit', '-q', '-m', 'one')
  end
  vim.fn.writefile({ 'a', 'changed', 'c' }, dir .. '/file.txt')
  if commits >= 2 then git('commit', '-q', '-am', 'two') end
  return dir, dir .. '/file.txt'
end

-- Open `file` at line 2 and run fn(buf); the buffer and `dir` go after
local function in_file(dir, file, fn)
  local buf = vim.fn.bufadd(file)
  vim.fn.bufload(buf)
  vim.api.nvim_set_current_buf(buf)
  vim.fn.cursor(2, 1)
  local ok, err = pcall(fn, buf)
  vim.api.nvim_set_current_buf(file_buf)
  vim.api.nvim_buf_delete(buf, { force = true })
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end

-- Run fn with `git` on PATH a stub: a call whose arguments contain `match`
-- runs the shell code `run`, any other runs the real git
local function with_git_stub(match, run, fn)
  local bin = vim.fn.tempname()
  vim.fn.mkdir(bin, 'p')
  vim.fn.writefile({
    '#!/bin/sh',
    'case "$*" in',
    '  *' .. vim.fn.shellescape(match) .. '*) ' .. run .. ' ;;',
    'esac',
    'exec ' .. vim.fn.shellescape(vim.fn.exepath('git')) .. ' "$@"',
  }, bin .. '/git')
  vim.fn.setfperm(bin .. '/git', 'rwxr-xr-x')
  local path = vim.env.PATH
  vim.env.PATH = bin .. ':' .. path
  local ok, err = pcall(fn)
  vim.env.PATH = path
  vim.fn.delete(bin, 'rf')
  if not ok then error(err, 0) end
end

-- add_comment('ISSUE') timed, with what it printed and notified
local function timed_add()
  local t0 = vim.uv.hrtime()
  local printed, notified = capture(function() qf.add_comment('ISSUE') end)
  return (vim.uv.hrtime() - t0) / 1e6, printed, notified
end

-- How many events the review's journal holds (0 with no journal yet)
local function events_logged()
  if not vim.uv.fs_stat(log_file) then return 0 end
  return #test_helper.log_records(log_file)
end

-- The add was refused by git: nothing logged, one ERROR naming `step` and
-- `why`, the text kept in register "
local function assert_refused(notified, step, why)
  assert.length(qf.comments(), 0, 'nothing added')
  assert.equals(events_logged(), 0, 'no event logged')
  assert.length(notified, 1, 'one message')
  assert.equals(notified[1].level, vim.log.levels.ERROR, 'an ERROR')
  assert.equals(notified[1].msg, 'quickfix-review: ISSUE comment was not added (' .. step .. ': ' .. why
    .. '); the text is in register "', 'naming the git step and why')
  assert.equals(vim.fn.getreg('"'), 'Test comment', 'the text is in register "')
end

assert.run_test('a comment added just before Neovim quits keeps its commit and diff snippet', function()
  reset()
  local dir, file = repo_file()
  local result = vim.system({
    vim.v.progpath, '--headless', '--clean',
    '--cmd', 'set rtp^=' .. test_helper.root,
    '-c', string.format('lua require("quickfix-review").setup({ storage_file = %q }); '
      .. 'vim.fn.input = function() return "at once" end; '
      .. 'vim.cmd("edit " .. vim.fn.fnameescape(%q)); vim.fn.cursor(2, 1); '
      .. 'require("quickfix-review").add_comment("ISSUE")', test_helper.storage_file, file),
    '-c', 'qall!',
  }):wait(30000)
  assert.equals(result.code, 0, 'the other Neovim exits cleanly: ' .. tostring(result.stderr))
  vim.api.nvim_exec_autocmds('FocusGained', {})
  local c = qf.comments()[1]
  assert.truthy(c, 'added')
  assert.truthy(c.context.commit, 'with the commit')
  assert.equals(c.context.snippet_source, 'diff', 'and the diff snippet')
  assert.contains(c.context.snippet, '+changed', 'of the change')
  assert.length(test_helper.log_ops(log_file, 'add'), 1, 'one add')
  assert.length(test_helper.log_ops(log_file, 'update'), 0, 'no update')
  vim.fn.delete(dir, 'rf')
  reset()
end)

assert.run_test('an add whose git rev-parse HEAD hangs is refused within the time limit', function()
  reset()
  local dir, file = repo_file()
  in_file(dir, file, function()
    with_git_stub('rev-parse --verify --quiet HEAD', 'exec sleep 5', function()
      local ms, _, notified = timed_add()
      assert.truthy(ms < 1000, 'returns in under 1 s, took ' .. ms)
      assert_refused(notified, 'git rev-parse HEAD', 'timed out after 0.5 s')
    end)
    local offered
    local input = vim.fn.input
    vim.fn.input = function(opts)
      offered = opts.default
      return ''
    end
    local ok, err = pcall(qf.add_comment, 'ISSUE')
    vim.fn.input = input
    if not ok then error(err, 0) end
    assert.equals(offered, 'Test comment', 'the next prompt on that line offers the text')
  end)
  reset()
end)

assert.run_test('an add whose git diff is late or fails is refused naming it', function()
  reset()
  local dir, file = repo_file()
  in_file(dir, file, function()
    with_git_stub('diff --no-color --unified=3 HEAD~1', 'exec sleep 5', function()
      local ms, _, notified = timed_add()
      assert.truthy(ms < 1000, 'returns in under 1 s, took ' .. ms)
      assert_refused(notified, 'git diff HEAD~1', 'timed out after 0.5 s')
    end)
    with_git_stub('diff --no-color', 'echo "fatal: boom" >&2; exit 128', function()
      local _, _, notified = timed_add()
      assert_refused(notified, 'git diff HEAD', 'fatal: boom')
    end)
  end)
  reset()
end)

assert.run_test('an add whose repository lookup hangs is refused, and so is the next in that folder', function()
  reset()
  local dir, file = repo_file()
  in_file(dir, file, function()
    with_git_stub('rev-parse --show-toplevel', 'exec sleep 5', function()
      local ms, _, notified = timed_add()
      assert.truthy(ms < 1000, 'returns in under 1 s, took ' .. ms)
      assert_refused(notified, 'git rev-parse --show-toplevel', 'timed out after 0.5 s')
    end)
    local ms, _, notified = timed_add()
    assert.truthy(ms < 100, 'the second add is refused at once, took ' .. ms)
    assert.length(notified, 1, 'one message')
    assert.equals(notified[1].level, vim.log.levels.ERROR, 'an ERROR')
    assert.truthy(notified[1].msg:find('(git rev-parse --show-toplevel: ', 1, true),
      'naming the lookup: ' .. notified[1].msg)
    assert.equals(events_logged(), 0, 'no event logged')
  end)
  reset()
end)

-- An add on line 2 of the current file succeeds silently with the buffer
-- snippet and no commit
local function assert_added_without_git()
  local _, printed, notified = timed_add()
  assert.length(notified, 0, 'no message')
  assert.length(printed, 1, 'only the added line')
  local c = qf.comments()[1]
  assert.truthy(c, 'added')
  assert.falsy(c.context.commit, 'no commit')
  assert.equals(c.context.snippet_source, 'buffer', 'the buffer snippet')
end

assert.run_test('outside git, without git, and with no commit an add has the buffer snippet', function()
  reset()
  local plain = vim.fn.tempname()
  vim.fn.mkdir(plain, 'p')
  vim.fn.writefile({ 'a', 'b', 'c' }, plain .. '/file.txt')
  in_file(plain, plain .. '/file.txt', assert_added_without_git)

  reset()
  local dir, file = repo_file()
  local empty = vim.fn.tempname()
  vim.fn.mkdir(empty, 'p')
  local path = vim.env.PATH
  vim.env.PATH = empty
  local ok, err = pcall(in_file, dir, file, assert_added_without_git)
  vim.env.PATH = path
  vim.fn.delete(empty, 'rf')
  if not ok then error(err, 0) end

  reset()
  dir, file = repo_file(0)
  in_file(dir, file, assert_added_without_git)
  reset()
end)

assert.run_test('an add on a repo\'s first commit has the commit and the diff snippet', function()
  reset()
  local dir, file = repo_file(1)
  in_file(dir, file, function()
    local _, _, notified = timed_add()
    assert.length(notified, 0, 'no message')
    local c = qf.comments()[1]
    assert.truthy(c, 'added')
    assert.truthy(c.context.commit, 'with the commit')
    assert.equals(c.context.snippet_source, 'diff', 'and the diff snippet')
    assert.contains(c.context.snippet, '+changed', 'of the change')
  end)
  reset()
end)

-- n bytes from a generator seeded with `seed`: the same seed, the same bytes
local function seeded_entropy(seed)
  local x = seed
  return function(n)
    local out = {}
    for i = 1, n do
      x = (x * 1103515245 + 12345) % 2147483648
      out[i] = string.char(math.floor(x / 65536) % 256)
    end
    return table.concat(out)
  end
end

-- The eids of every event in the segment at `path`
local function eids_in(path)
  local out = {}
  for _, line in ipairs(vim.fn.readfile(path)) do
    local ok, ev = pcall(vim.json.decode, line)
    if ok and type(ev) == 'table' and ev.eid then table.insert(out, ev.eid) end
  end
  return out
end

assert.run_test('two stores alternating adds and syncs: each advances only when it runs, with its own event ids, '
  .. 'and lists what the default store lists', function()
  reset()
  local state = require('quickfix-review.store.state')
  local store = require('quickfix-review.store')
  local journal = require('quickfix-review.store.journal')
  local loc = require('quickfix-review.store.location').resolve()
  local function review() return loc end
  local stores = {
    state.new({ review = review, random = seeded_entropy(1) }),
    state.new({ review = review, random = seeded_entropy(2) }),
  }
  local schedule = seeded_entropy(42)
  local adds = { 0, 0 }
  for step = 1, 40 do
    local r = schedule(1):byte()
    local i = r % 2 + 1
    local mine, other_store = stores[i], stores[3 - i]
    local before, other_before = mine:run(journal.position), other_store:run(journal.position)
    if math.floor(r / 2) % 2 == 0 then
      adds[i] = adds[i] + 1
      assert.truthy(mine:run(store.add, { filename = abs, lnum = step % 5 + 1, kind = 'note', body = 'step ' .. step }),
        'added at step ' .. step)
      assert.truthy(mine:run(journal.position).offset ~= before.offset, 'the adding store advanced at step ' .. step)
    else
      mine:run(store.all)
    end
    assert.truthy(vim.deep_equal(other_store:run(journal.position), other_before),
      'the other store stays where it was at step ' .. step)
  end
  assert.truthy(adds[1] > 0 and adds[2] > 0, 'both stores added')
  assert.equals(state.current(), state.default(), 'the default store is working again')

  local eids, nonces, n = {}, {}, 0
  for _, eid in ipairs(eids_in(log_file)) do
    assert.falsy(eids[eid], 'event id ' .. eid .. ' is unique')
    eids[eid] = true
    local nonce = eid:match('^(.-)%-')
    if not nonces[nonce] then n = n + 1 end
    nonces[nonce] = true
  end
  assert.truthy(n >= 2, 'the stores mint ids from different nonces')

  local function ids(list) return vim.tbl_map(function(c) return c.id end, list) end
  local expected = ids(store.all())
  assert.length(expected, adds[1] + adds[2], 'the default store lists every add')
  assert.truthy(vim.deep_equal(ids(stores[1]:run(store.all)), expected), 'store A lists what the default store lists')
  assert.truthy(vim.deep_equal(ids(stores[2]:run(store.all)), expected), 'store B lists what the default store lists')
  reset()
end)

test_helper.cleanup_test_environment()

return assert
