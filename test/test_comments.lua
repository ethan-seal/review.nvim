-- Tests for comment add/delete operations
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning comment tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file([[
line 1
line 2
line 3
line 4
line 5
line 6
line 7
line 8
line 9
line 10
]])

assert.run_test('add single line ISSUE comment', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].lnum, 5, 'comment line number')
  assert.equals(list[1].end_lnum, 5, 'comment end line')
  assert.equals(list[1].kind, 'issue', 'comment kind')
end)

assert.run_test('add multiline ISSUE comment', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 3, 7 }, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].lnum, 3, 'comment start line')
  assert.equals(list[1].end_lnum, 7, 'comment end line')
  assert.equals(list[1].kind, 'issue', 'comment kind')
  assert.equals(list[1].body, 'Test comment', 'body has no prefix')
  assert.equals(require('review.store').headline(list[1]), '[ISSUE:L3-7] Test comment', 'shown with its range')
end)

assert.run_test('add SUGGESTION comment', function()
  qf.clear_review()
  vim.fn.cursor(2, 1)
  qf.add_comment('SUGGESTION', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].kind, 'suggestion', 'comment type')
end)

assert.run_test('add NOTE comment', function()
  qf.clear_review()
  vim.fn.cursor(4, 1)
  qf.add_comment('NOTE', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].kind, 'note', 'comment type')
end)

assert.run_test('add PRAISE comment', function()
  qf.clear_review()
  vim.fn.cursor(6, 1)
  qf.add_comment('PRAISE', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].kind, 'praise', 'comment type')
end)

assert.run_test('add QUESTION comment', function()
  qf.clear_review()
  vim.fn.cursor(7, 1)
  qf.add_comment('QUESTION', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].kind, 'question', 'comment type')
end)

assert.run_test('add INSIGHT comment', function()
  qf.clear_review()
  vim.fn.cursor(8, 1)
  qf.add_comment('INSIGHT', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 1, 'comment count')
  assert.equals(list[1].kind, 'insight', 'comment type')
end)

assert.run_test('add_comment with text adds that body with no float', function()
  qf.clear_review()
  local compose, real_print = require('review.compose'), _G.print
  local open = compose.open
  local printed = {}
  compose.open = function() error('the float was opened', 0) end
  _G.print = function(m) table.insert(printed, m) end
  vim.fn.cursor(3, 1)
  local ok, err = pcall(function()
    qf.add_comment('ISSUE', nil, 'looks off')
    qf.add_comment('NOTE', { 5, 6 }, 'two\nlines')
  end)
  compose.open, _G.print = open, real_print
  if not ok then error(err, 0) end
  local list = qf.comments()
  assert.length(list, 2, 'two comments')
  assert.equals(list[1].body, 'looks off', 'the given body')
  assert.equals(list[1].lnum, 3, 'on the cursor line')
  assert.equals(list[2].body, 'two\nlines', 'a multi-line body kept')
  assert.equals(list[2].lnum, 5, 'range start')
  assert.equals(list[2].end_lnum, 6, 'range end')
  assert.length(printed, 2, 'one message each')
  assert.truthy(printed[2]:find('NOTE added to ', 1, true) and printed[2]:find(':5-6', 1, true),
    'the add message: ' .. tostring(printed[2]))
  qf.clear_review()
end)

assert.run_test('add_comment with blank text adds nothing', function()
  qf.clear_review()
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE', nil, '')
  qf.add_comment('ISSUE', nil, '  ')
  qf.add_comment('ISSUE', nil, ' \n\t')
  assert.length(qf.comments(), 0, 'nothing added')
end)

assert.run_test('delete single line comment', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  assert.length(qf.comments(), 1, 'comment added')

  qf.delete_comment({ 5, 5 })
  assert.length(qf.comments(), 0, 'comment deleted')
end)

assert.run_test('delete multiline comment', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 2, 6 }, 'Test comment')
  assert.length(qf.comments(), 1, 'multiline comment added')

  qf.delete_comment({ 3, 4 }) -- Delete by overlapping range
  assert.length(qf.comments(), 0, 'multiline comment deleted')
end)

assert.run_test('delete does not affect other comments', function()
  qf.clear_review()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  vim.fn.cursor(8, 1)
  qf.add_comment('NOTE', nil, 'Test comment')
  assert.length(qf.comments(), 2, 'two comments added')

  qf.delete_comment({ 2, 2 })
  local list = qf.comments()
  assert.length(list, 1, 'one comment remains')
  assert.equals(list[1].kind, 'note', 'correct comment remains')
end)

assert.run_test('multiple comments on same line', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  vim.fn.cursor(5, 1)
  qf.add_comment('NOTE', nil, 'Test comment')

  local list = qf.comments()
  assert.length(list, 2, 'two comments on same line')
end)

assert.run_test('clear_review removes all comments', function()
  qf.clear_review()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE', nil, 'Test comment')
  vim.fn.cursor(5, 1)
  qf.add_comment('SUGGESTION', nil, 'Test comment')
  assert.length(qf.comments(), 3, 'three comments added')

  qf.clear_review()
  assert.length(qf.comments(), 0, 'all comments cleared')
end)

local store = require('review.store')
local snapshots = require('review.snapshots')
local utils = require('review.utils')
local abs = vim.fn.fnamemodify(test_file, ':p')
local file_buf = vim.api.nvim_get_current_buf()

-- Run fn with vim.notify replaced by a recorder; returns the recorded calls
local function capture_notify(fn)
  local calls = {}
  local original = vim.notify
  vim.notify = function(msg, level) table.insert(calls, { msg = msg, level = level }) end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
  return calls
end

local function count_level(calls, level)
  local n = 0
  for _, c in ipairs(calls) do
    if c.level == level then n = n + 1 end
  end
  return n
end

-- Run fn in a fresh scratch buffer with this name and buftype, then go back
local function in_scratch(name, buftype, fn)
  local buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].buftype = buftype
  if name then vim.api.nvim_buf_set_name(buf, name) end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'a', 'b', 'c' })
  local ok, err = pcall(fn)
  vim.api.nvim_set_current_buf(file_buf)
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then error(err, 0) end
end

assert.run_test('a nofile scratch buffer is refused with a warning', function()
  qf.clear_review()
  in_scratch('scratch-notes', 'nofile', function()
    vim.fn.cursor(1, 1)
    local calls = capture_notify(function() qf.add_comment('ISSUE', nil, 'Test comment') end)
    assert.equals(count_level(calls, vim.log.levels.WARN), 1, 'one warning')
  end)
  assert.length(qf.comments(), 0, 'no comment added')
end)

assert.run_test('an unnamed buffer is refused with a warning', function()
  qf.clear_review()
  in_scratch(nil, '', function()
    local calls = capture_notify(function() qf.add_comment('NOTE', nil, 'Test comment') end)
    assert.equals(count_level(calls, vim.log.levels.WARN), 1, 'one warning')
  end)
  assert.length(qf.comments(), 0, 'no comment added')
end)

assert.run_test('diff-plugin buffers that show no file are refused', function()
  local names = {
    'diffview://null',
    'diffview:///repo/panels/1/DiffviewFilePanel',
    'fugitive://' .. vim.fn.getcwd() .. '/.git//',
    'fugitive://' .. vim.fn.getcwd() .. '/.git//0123456789abcdef0123456789abcdef01234567',
    -- A dir that merely starts with .git is not a git dir
    'fugitive://' .. vim.fn.getcwd() .. '/.gitrepos/foo//0/file.txt',
  }
  for _, name in ipairs(names) do
    qf.clear_review()
    local adds = #test_helper.log_ops(test_helper.events_path(), 'add')
    in_scratch(name, 'nofile', function()
      vim.fn.cursor(1, 1)
      local calls = capture_notify(function() qf.add_comment('NOTE', nil, 'Test comment') end)
      assert.equals(count_level(calls, vim.log.levels.WARN), 1, 'one warning for ' .. name)
    end)
    assert.length(qf.comments(), 0, 'no comment added for ' .. name)
    assert.equals(#test_helper.log_ops(test_helper.events_path(), 'add'), adds, 'nothing logged for ' .. name)
  end
end)

assert.run_test('a diffview buffer (buftype nofile) is still accepted', function()
  qf.clear_review()
  in_scratch('diffview:///no-such-repo/.git/abc123/test_file.txt', 'nofile', function()
    vim.fn.cursor(2, 1)
    local calls = capture_notify(function() qf.add_comment('NOTE', nil, 'Test comment') end)
    assert.equals(count_level(calls, vim.log.levels.WARN), 0, 'no warning')
  end)
  local list = qf.comments()
  assert.length(list, 1, 'comment added')
  assert.equals(list[1].filename, '/no-such-repo/test_file.txt', 'real file path recorded')
  -- Anchored to what the reviewer saw: the diff buffer's revision
  local anchor = list[1].anchor
  assert.truthy(type(anchor.sha) == 'string', 'snapshot taken')
  assert.truthy(vim.deep_equal(snapshots.get(anchor.sha), { 'a', 'b', 'c' }), 'snapshot is the diff buffer')
  assert.truthy(vim.deep_equal(anchor.lines, { 'b' }), 'anchor lines from the diff buffer')
  qf.clear_review()
end)

assert.run_test('a fugitive buffer with a percent-encoded name stores the decoded path', function()
  qf.clear_review()
  in_scratch('fugitive://' .. vim.fn.getcwd() .. '/.git//0/notes%231.md', 'nofile', function()
    vim.fn.cursor(2, 1)
    local calls = capture_notify(function() qf.add_comment('NOTE', nil, 'Test comment') end)
    assert.equals(count_level(calls, vim.log.levels.WARN), 0, 'no warning')
  end)
  local list = qf.comments()
  assert.length(list, 1, 'comment added')
  assert.truthy(list[1].filename:sub(-#'/notes#1.md') == '/notes#1.md',
    'decoded file name recorded: ' .. list[1].filename)
  qf.clear_review()
end)

assert.run_test('a gitsigns index buffer stores the real path, not the gitsigns name', function()
  qf.clear_review()
  in_scratch('gitsigns://' .. vim.fn.getcwd() .. '/.git//:0:test_file.txt', 'acwrite', function()
    vim.fn.cursor(2, 1)
    qf.add_comment('NOTE', nil, 'Test comment')
  end)
  local list = qf.comments()
  assert.length(list, 1, 'comment added')
  assert.falsy(list[1].filename:match('^gitsigns://'), 'no gitsigns:// path stored')
  assert.equals(list[1].filename, vim.fn.getcwd() .. '/test_file.txt', 'real file path recorded')
  qf.clear_review()
end)

assert.run_test('store.add reports whether the comment was added', function()
  qf.clear_review()
  assert.equals(store.add({ filename = '', lnum = 1, text = '[NOTE] x' }), false, 'no file: refused')
  assert.length(qf.comments(), 0, 'nothing stored')
  assert.equals(store.add({ filename = abs, lnum = 1, text = '[NOTE] x' }), true, 'added')
  assert.length(qf.comments(), 1, 'stored')
  qf.clear_review()
end)

assert.run_test('jump to a comment past the end of the file lands on the last line', function()
  qf.clear_review()
  store.add({ filename = abs, lnum = 50, end_lnum = 50, text = '[NOTE] beyond the end' })
  vim.fn.cursor(1, 1)
  local ok, err = pcall(qf.jump_comment, 1)
  vim.wait(50, function() return false end)
  assert.truthy(ok, 'jump does not error: ' .. tostring(err))
  assert.equals(vim.api.nvim_get_current_buf(), file_buf, 'same buffer')
  assert.equals(vim.fn.line('.'), 10, 'clamped to line 10')
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  qf.clear_review()
end)

assert.run_test('jump treats a comment made through a symlink as this file', function()
  qf.clear_review()
  local link = vim.fn.tempname() .. '-link.txt'
  assert.truthy(vim.uv.fs_symlink(abs, link), 'symlink created')
  local ok, err = pcall(function()
    store.add({ filename = link, lnum = 3, text = '[NOTE] via link' })
    store.add({ filename = abs, lnum = 8, text = '[NOTE] direct' })
    vim.fn.cursor(1, 1)

    local lines = {}
    for _ = 1, 3 do
      qf.jump_comment(1)
      vim.wait(50, function() return false end)
      vim.api.nvim_exec_autocmds('CursorMoved', {})
      assert.equals(vim.api.nvim_get_current_buf(), file_buf, 'stays in the file buffer')
      table.insert(lines, vim.fn.line('.'))
    end
    assert.equals(table.concat(lines, ','), '3,8,3', 'next visits L3, L8, then wraps to L3')
    qf.jump_comment(-1)
    vim.wait(50, function() return false end)
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    assert.equals(vim.fn.line('.'), 8, 'previous from L3 wraps to L8')
  end)
  os.remove(link)
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('jump_comment float skipped when the cursor moved first', function()
  qf.clear_review()
  vim.cmd('only')
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE', nil, 'Test comment')
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  vim.fn.cursor(1, 1)
  qf.jump_comment(1)
  assert.equals(vim.fn.line('.'), 3, 'on the next comment')
  -- Moved before the scheduled view runs
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  local function floats()
    return vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end,
      vim.api.nvim_list_wins())
  end
  vim.wait(100, function() return #floats() > 0 end)
  assert.length(floats(), 0, 'no float')
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  qf.clear_review()
end)

-- The preview qf.view_comment opened, and the floats open now
local function open_preview()
  qf.clear_review()
  vim.cmd('only')
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  qf.view_comment()
end
local function open_floats()
  return vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end,
    vim.api.nvim_list_wins())
end

assert.run_test('the preview closes on a CursorMoved elsewhere', function()
  open_preview()
  assert.length(open_floats(), 1, 'preview open')
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  assert.length(open_floats(), 0, 'preview closed')
  qf.clear_review()
end)

assert.run_test('the preview closes on BufLeave', function()
  open_preview()
  assert.length(open_floats(), 1, 'preview open')
  vim.api.nvim_exec_autocmds('BufLeave', {})
  assert.length(open_floats(), 0, 'preview closed')
  qf.clear_review()
end)

assert.run_test('jump crosses files in filename order and wraps across files', function()
  qf.clear_review()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local body = {}
  for i = 1, 10 do body[i] = 'line ' .. i end
  local a, b = dir .. '/a.txt', dir .. '/b.txt'
  vim.fn.writefile(body, a)
  vim.fn.writefile(body, b)
  local ok, err = pcall(function()
    store.add({ filename = a, lnum = 2, text = '[NOTE] a2' })
    store.add({ filename = a, lnum = 5, text = '[NOTE] a5' })
    store.add({ filename = b, lnum = 4, text = '[NOTE] b4' })
    vim.cmd('edit ' .. vim.fn.fnameescape(a))
    vim.fn.cursor(1, 1)

    local function step(direction)
      qf.jump_comment(direction)
      vim.wait(50, function() return false end)
      vim.api.nvim_exec_autocmds('CursorMoved', {})
      return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':t'):sub(1, 1) .. ':' .. vim.fn.line('.')
    end
    local visited = {}
    for _ = 1, 4 do table.insert(visited, step(1)) end
    assert.equals(table.concat(visited, ','), 'a:2,a:5,b:4,a:2', 'next visits a, then b, then wraps to a')
    assert.equals(step(-1), 'b:4', 'previous from the first comment wraps back to b')
    assert.equals(step(-1), 'a:5', 'previous from b goes back to a')
  end)
  vim.api.nvim_set_current_buf(file_buf)
  for _, path in ipairs({ a, b }) do
    local buf = vim.fn.bufnr(path)
    if buf > 0 then vim.cmd('bwipeout! ' .. buf) end
  end
  vim.fn.delete(dir, 'rf')
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('comment-type cycling walks the configured order and wraps both ways', function()
  local types = utils.get_comment_types()
  local n = #types
  assert.truthy(n > 1, 'several comment types configured')
  local index_of = {}
  for i, t in ipairs(types) do index_of[t] = i end

  local seen = {}
  for i = 1, n do seen[i] = qf.cycle_next_comment_type() end
  local k = index_of[seen[1]]
  assert.truthy(k, 'cycled to a configured type: ' .. tostring(seen[1]))
  for i = 1, n do
    assert.equals(seen[i], types[((k + i - 2) % n) + 1], 'next #' .. i .. ' follows the configured order')
  end
  -- n steps land one before the first: the walk wrapped round once
  assert.equals(seen[n], types[((k - 2) % n) + 1], 'next wraps past the last type')

  assert.equals(qf.cycle_previous_comment_type(), types[((k - 3) % n) + 1], 'previous steps back one')
  local back = {}
  for i = 1, n do back[i] = qf.cycle_previous_comment_type() end
  assert.equals(back[n], types[((k - 3) % n) + 1], 'previous wraps round to the same type')

  qf.clear_review()
  vim.fn.cursor(4, 1)
  qf.add_comment_cycle()
  test_helper.type_comment('Test comment')
  local list = qf.comments()
  assert.length(list, 1, 'cycle comment added')
  assert.equals(list[1].kind, back[n], 'comment uses the current cycle type')
  qf.clear_review()
end)

assert.run_test('setup() with fewer types resets a cycle past the end', function()
  local base = { sign = 'X', highlight = 'DiagnosticInfo' }
  local function types(names)
    local t = {}
    for _, name in ipairs(names) do t[name] = vim.tbl_extend('force', base, { description = name }) end
    return t
  end
  local ok, err = pcall(function()
    qf.setup({ storage_file = test_helper.storage_file, comment_types = types({ 'aaa', 'bbb', 'ccc' }) })
    -- Walk the cycle round to ccc
    local current
    for _ = 1, 3 do
      current = qf.cycle_next_comment_type()
      if current == 'ccc' then break end
    end
    assert.equals(current, 'ccc', 'cycled to the last type')

    qf.setup({ storage_file = test_helper.storage_file, comment_types = types({ 'aaa', 'bbb' }) })
    assert.equals(qf.cycle_next_comment_type(), 'bbb', 'next from the first type after the reset')
    assert.falsy(vim.api.nvim_get_commands({}).ReviewAddCcc, ':ReviewAddCcc deleted with its type')
    assert.equals(qf.cycle_previous_comment_type(), 'aaa', 'previous works too')
    qf.clear_review()
    vim.fn.cursor(4, 1)
    qf.add_comment_cycle()
    test_helper.type_comment('Test comment')
    local list = qf.comments()
    assert.length(list, 1, 'cycle comment added')
    assert.equals(list[1].kind, 'aaa', 'comment uses a still-configured type')

    -- A current type that is still configured survives setup()
    qf.cycle_next_comment_type()
    qf.setup({ storage_file = test_helper.storage_file, comment_types = types({ 'aaa', 'bbb', 'ccc' }) })
    assert.equals(qf.cycle_next_comment_type(), 'ccc', 'kept bbb across setup()')
  end)
  qf.clear_review()
  test_helper.setup_test_environment()
  if not ok then error(err, 0) end
end)

assert.run_test('summary_data counts every configured type in a fixed order', function()
  qf.clear_review()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  vim.fn.cursor(3, 1)
  qf.add_comment('QUESTION', nil, 'Test comment')

  local data = qf.summary_data()
  assert.equals(data.total, 3, 'total')
  local names, counts = {}, {}
  for _, entry in ipairs(data.by_type) do
    table.insert(names, entry[1])
    counts[entry[1]] = entry[2]
  end
  assert.equals(table.concat(names, ','), table.concat(utils.get_comment_types(), ','), 'all types, in order')
  assert.equals(names[1], 'issue', 'issue first')
  assert.equals(counts.issue, 2, 'two issues')
  assert.equals(counts.question, 1, 'one question')
  assert.equals(counts.note, 0, 'no notes')
  assert.equals(vim.inspect(qf.summary_data()), vim.inspect(data), 'same result on repeat')
  qf.summary()
  qf.clear_review()
end)

-- :ReviewClear with vim.fn.confirm stubbed to return `answer`; returns how
-- many times confirm was asked
local function review_clear(cmd, answer)
  local asked = 0
  local original = vim.fn.confirm
  vim.fn.confirm = function() asked = asked + 1 return answer end
  local ok, err = pcall(vim.cmd, cmd)
  vim.fn.confirm = original
  if not ok then error(err, 0) end
  return asked
end

vim.g.loaded_review = nil
vim.cmd('runtime plugin/review.lua')

assert.run_test(':ReviewClear asks first and keeps comments on No', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 1, 1 }, 'Test comment')
  assert.equals(review_clear('ReviewClear', 2), 1, 'asked once')
  assert.length(qf.comments(), 1, 'nothing cleared')
end)

assert.run_test(':ReviewClear clears on Yes', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 1, 1 }, 'Test comment')
  assert.equals(review_clear('ReviewClear', 1), 1, 'asked once')
  assert.length(qf.comments(), 0, 'cleared')
end)

assert.run_test(':ReviewClear! clears without asking', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 1, 1 }, 'Test comment')
  assert.equals(review_clear('ReviewClear!', 2), 0, 'not asked')
  assert.length(qf.comments(), 0, 'cleared')
end)

-- Run fn with print replaced by a recorder; returns the printed lines
local function capture_print(fn)
  local lines = {}
  local original = print
  _G.print = function(...) table.insert(lines, table.concat(vim.tbl_map(tostring, { ... }), ' ')) end
  local ok, err = pcall(fn)
  _G.print = original
  if not ok then error(err, 0) end
  return lines
end

-- A comment with the agent's answers `texts` in order, then, for each of
-- `after`, a 'reply' (your reply) or 'approve'; returns the comment
local function answered(lnum, texts, after)
  qf.add_comment('ISSUE', { lnum, lnum }, 'Test comment')
  local list = qf.comments()
  local id = list[#list].id
  for _, text in ipairs(texts) do
    assert.equals(store.respond(id, text), 'responded', 'respond')
  end
  for _, step in ipairs(after or {}) do
    if step == 'approve' then
      assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'replied', 'approve')
    else
      assert.equals(store.reply(id, 'user', 'reply', 'ok'), 'replied', 'user reply')
    end
  end
  return store.get(id)
end

assert.run_test('awaits_approval needs an agent answer last that asks for a decision', function()
  qf.clear_review()
  local function awaits(text, after)
    local c = answered(1, { text }, after)
    local result = store.awaits_approval(c)
    qf.clear_review()
    return result
  end
  assert.equals(awaits('Plan\n\nrecommendation: rename it'), true, 'last paragraph Recommendation')
  assert.equals(awaits('Recommendation: rename it\n  \nDetails follow'), false, 'Recommendation in an earlier paragraph')
  assert.equals(awaits('Approve this?'), true, 'Approve this?')
  assert.equals(awaits('OK, should I rename it?  '), true, 'should I, trailing whitespace')
  assert.equals(awaits('Should it stay?'), false, 'should it is not should I')
  assert.equals(awaits('Should I? Done.'), false, 'does not end with a question')
  assert.equals(awaits('Done: renamed it'), false, 'asks nothing')
  assert.equals(awaits('Fine.\n\nShould I rename it?'), true, 'question after a blank line')
  assert.equals(awaits('Should I rename it? Why?'), false, 'the final question is another')
  assert.equals(awaits('Should I rename it?', { 'reply' }), false, 'your reply is last')
  assert.equals(awaits('Should I rename it?', { 'approve' }), false, 'approved')
  local none = store.awaits_approval({ id = 'x' })
  assert.equals(none, false, 'no turns')
end)

assert.run_test('summary_data and :ReviewSummary count approved and awaiting comments', function()
  qf.clear_review()
  answered(1, { 'Recommendation: rename it' }, { 'approve' })
  answered(2, { 'Recommendation: rename it' })
  answered(3, { 'Should I rename it?' })
  answered(4, { 'Done: renamed it' })
  qf.add_comment('ISSUE', { 5, 5 }, 'Test comment')
  local data = qf.summary_data()
  assert.equals(data.total, 5, 'total')
  assert.equals(vim.inspect(data.approval), vim.inspect({ approved = 1, awaiting = 2 }), 'approval')
  local out = capture_print(function() vim.cmd('ReviewSummary') end)
  assert.length(out, 2, 'two lines')
  assert.equals(out[2], 'Approved: 1/3 (2 awaiting approval)', 'second line')
  qf.clear_review()
end)

assert.run_test(':ReviewSummary with no answers counts nothing', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 1, 1 }, 'Test comment')
  qf.add_comment('NOTE', { 2, 2 }, 'Test comment')
  local out = capture_print(function() vim.cmd('ReviewSummary') end)
  assert.length(out, 2, 'two lines')
  assert.equals(out[2], 'Approved: 0/0 (0 awaiting approval)', 'second line')
  qf.clear_review()
end)

local function restores()
  return #test_helper.log_ops(test_helper.events_path(), 'restore')
end

assert.run_test(':ReviewRestore brings back the last deleted comment', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 2, 2 }, 'Test comment')
  qf.add_comment('NOTE', { 5, 5 }, 'Test comment')
  local before = vim.deepcopy(qf.comments()[2])
  qf.delete_comment({ 5, 5 })
  assert.length(qf.comments(), 1, 'deleted')
  local n = restores()
  local out = capture_print(function() vim.cmd('ReviewRestore') end)
  assert.equals(restores(), n + 1, 'one restore event')
  local list = qf.comments()
  assert.length(list, 2, 'back')
  assert.equals(list[2].id, before.id, 'same id')
  assert.equals(list[2].body, before.body, 'same body')
  assert.equals(list[2].kind, before.kind, 'same kind')
  assert.equals(list[2].lnum, 5, 'same line')
  assert.truthy(out[1] and out[1]:find('Restored 1', 1, true), 'reported: ' .. tostring(out[1]))
  qf.clear_review()
end)

assert.run_test(':ReviewRestore after :ReviewClear asks and restores all of it', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 1, 1 }, 'Test comment')
  qf.add_comment('NOTE', { 3, 3 }, 'Test comment')
  qf.add_comment('PRAISE', { 5, 5 }, 'Test comment')
  local ids = {}
  for i, c in ipairs(qf.comments()) do ids[i] = c.id end
  review_clear('ReviewClear', 1)
  assert.length(qf.comments(), 0, 'cleared')

  local n = restores()
  local prompt
  local original = vim.fn.confirm
  vim.fn.confirm = function(msg) prompt = msg return 2 end
  local ok, err = pcall(vim.cmd, 'ReviewRestore')
  vim.fn.confirm = original
  if not ok then error(err, 0) end
  assert.truthy(prompt and prompt:find('3', 1, true), 'asked with the count: ' .. tostring(prompt))
  assert.equals(restores(), n, 'No: nothing logged')
  assert.length(qf.comments(), 0, 'No: nothing restored')

  assert.equals(review_clear('ReviewRestore', 1), 1, 'asked once')
  assert.equals(restores(), n + 3, 'three restore events')
  local back = {}
  for i, c in ipairs(qf.comments()) do back[i] = c.id end
  table.sort(ids)
  table.sort(back)
  assert.equals(table.concat(back, ','), table.concat(ids, ','), 'the same ids are back')
  qf.clear_review()
end)

assert.run_test('restoring a clear is one append under one lock', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 1, 1 }, 'Test comment')
  qf.add_comment('NOTE', { 3, 3 }, 'Test comment')
  qf.add_comment('PRAISE', { 5, 5 }, 'Test comment')
  qf.clear_review()
  local log = require('review.log')
  local lock = require('review.store.lock')
  local append, with_lock = log.append, lock.with_lock
  local appends, locks, sizes = 0, 0, {}
  log.append = function(path, events, mode)
    appends = appends + 1
    table.insert(sizes, #events)
    return append(path, events, mode)
  end
  lock.with_lock = function(...)
    locks = locks + 1
    return with_lock(...)
  end
  local ok, err = pcall(review_clear, 'ReviewRestore', 1)
  log.append, lock.with_lock = append, with_lock
  if not ok then error(err, 0) end
  assert.equals(appends, 1, 'one append')
  assert.equals(sizes[1], 3, 'holding three events')
  assert.equals(locks, 1, 'one lock')
  assert.length(qf.comments(), 3, 'all back')
  qf.clear_review()
end)

assert.run_test('a change renders after the lock is released', function()
  qf.clear_review()
  local store = require('review.store')
  local held = {}
  store.set_on_change(function()
    table.insert(held, require('review.store.lock').held(test_helper.flock_path()) and 1 or 0)
  end)
  local ok, err = pcall(qf.add_comment, 'ISSUE', { 2, 2 }, 'Test comment')
  -- Restores the real on_change handler
  qf = test_helper.setup_test_environment()
  if not ok then error(err, 0) end
  assert.truthy(#held >= 1, 'on_change ran')
  for i, h in ipairs(held) do
    assert.equals(h, 0, 'the lock is not held during on_change #' .. i)
  end
  assert.length(qf.comments(), 1, 'the comment is there')
  qf.clear_review()
end)

assert.run_test(':ReviewRestore of a live id says so and logs nothing', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 2, 2 }, 'Test comment')
  local id = qf.comments()[1].id
  local n = restores()
  local out = capture_print(function() vim.cmd('ReviewRestore ' .. id) end)
  assert.equals(restores(), n, 'no restore event')
  assert.length(qf.comments(), 1, 'unchanged')
  assert.truthy(out[1] and out[1]:find(id, 1, true) and out[1]:find('live', 1, true),
    'message names the id: ' .. tostring(out[1]))
  out = capture_print(function() vim.cmd('ReviewRestore 0000nosuchid0000') end)
  assert.equals(restores(), n, 'unknown id: no restore event')
  assert.truthy(out[1] and out[1]:find('0000nosuchid0000', 1, true), 'unknown id named: ' .. tostring(out[1]))
  qf.clear_review()
end)

assert.run_test(':ReviewRestore <id> restores that comment; completion lists the trash', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 2, 2 }, 'Test comment')
  qf.add_comment('NOTE', { 4, 4 }, 'Test comment')
  local first = qf.comments()[1].id
  local second = qf.comments()[2].id
  qf.delete_comment({ 2, 2 })
  qf.delete_comment({ 4, 4 })
  local completions = vim.fn.getcompletion('ReviewRestore ', 'cmdline')
  assert.truthy(vim.tbl_contains(completions, first) and vim.tbl_contains(completions, second),
    'trash ids completed')
  local narrowed = vim.fn.getcompletion('ReviewRestore ' .. first:sub(1, 6), 'cmdline')
  assert.truthy(vim.tbl_contains(narrowed, first), 'prefix keeps the match')
  vim.cmd('ReviewRestore ' .. first)
  local list = qf.comments()
  assert.length(list, 1, 'one back')
  assert.equals(list[1].id, first, 'the named one')
  assert.falsy(vim.tbl_contains(vim.fn.getcompletion('ReviewRestore ', 'cmdline'), first),
    'restored id no longer completed')
  assert.truthy(vim.tbl_contains(vim.fn.getcompletion('ReviewHistory ', 'cmdline'), first),
    'history completes live ids')
  qf.clear_review()
end)

assert.run_test(':3,5ReviewAddNote adds a range comment', function()
  qf.clear_review()
  vim.cmd('3,5ReviewAddNote')
  test_helper.type_comment('Test comment')
  local list = qf.comments()
  assert.length(list, 1, 'one comment')
  assert.equals(list[1].lnum, 3, 'start line')
  assert.equals(list[1].end_lnum, 5, 'end line')
  assert.equals(list[1].kind, 'note', 'kind')
  qf.clear_review()
end)

assert.run_test(':ReviewAdd {type} adds at the cursor or over a range', function()
  qf.clear_review()
  vim.fn.cursor(2, 1)
  vim.cmd('ReviewAdd question')
  test_helper.type_comment('Test comment')
  vim.cmd('2,4ReviewAdd issue')
  test_helper.type_comment('Test comment')
  local list = qf.comments()
  assert.length(list, 2, 'two comments')
  local by_kind = {}
  for _, c in ipairs(list) do by_kind[c.kind] = c end
  assert.equals(by_kind.question.lnum, 2, 'question at the cursor')
  assert.equals(by_kind.question.end_lnum, 2, 'question is one line')
  assert.equals(by_kind.issue.lnum, 2, 'issue start')
  assert.equals(by_kind.issue.end_lnum, 4, 'issue end')
  qf.clear_review()
end)

assert.run_test(':ReviewAdd completes the configured types', function()
  local all = vim.fn.getcompletion('ReviewAdd ', 'cmdline')
  for _, t in ipairs({ 'issue', 'suggestion', 'note', 'praise', 'question', 'insight' }) do
    assert.truthy(vim.tbl_contains(all, t), 'completes ' .. t)
  end
  assert.truthy(vim.deep_equal(vim.fn.getcompletion('ReviewAdd in', 'cmdline'), { 'insight' }), 'prefix narrows')
end)

assert.run_test(':3,4ReviewDelete deletes comments in the range', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 4, 6 }, 'Test comment')
  qf.add_comment('NOTE', { 8, 8 }, 'Test comment')
  vim.cmd('3,4ReviewDelete')
  local list = qf.comments()
  assert.length(list, 1, 'one left')
  assert.equals(list[1].lnum, 8, 'the one outside the range')
  qf.clear_review()
end)

local function deletes()
  return #test_helper.log_ops(test_helper.events_path(), 'delete')
end

-- Run fn with vim.ui.select answering with choose(items) (nil cancels);
-- returns the format_item rows of every picker shown
local function with_select(choose, fn)
  local shown = {}
  local original = vim.ui.select
  vim.ui.select = function(items, opts, on_choice)
    table.insert(shown, vim.tbl_map(opts.format_item, items))
    on_choice(choose(items))
  end
  local ok, err = pcall(fn)
  vim.ui.select = original
  if not ok then error(err, 0) end
  return shown
end

-- Two comments covering line 5: a range one starting earlier, then a
-- single-line one. Returns their ids in that (picker) order.
local function two_on_line_5()
  qf.clear_review()
  qf.add_comment('ISSUE', { 3, 6 }, 'Test comment')
  vim.fn.cursor(5, 1)
  qf.add_comment('NOTE', nil, 'Test comment')
  local ids = {}
  for _, c in ipairs(qf.comments()) do ids[c.kind] = c.id end
  vim.fn.cursor(5, 1)
  return { ids.issue, ids.note }
end

assert.run_test('delete at cursor with two comments deletes only the picked one', function()
  local ids = two_on_line_5()
  local printed
  local shown = with_select(function(items) return items[2] end, function()
    printed = capture_print(function() qf.delete_comment() end)
  end)
  assert.length(shown, 1, 'one picker')
  assert.length(shown[1], 2, 'both comments offered')
  assert.truthy(shown[1][1]:find('ISSUE', 1, true), 'range comment first (starts earlier)')
  local list = qf.comments()
  assert.length(list, 1, 'one comment left')
  assert.equals(list[1].id, ids[1], 'the other comment survives')
  assert.equals(printed[1], string.format('Deleted 1 comment(s) from %s:5',
    vim.fn.fnamemodify(abs, ':.')), 'says so')
  qf.clear_review()
end)

assert.run_test('delete at cursor: a cancelled picker deletes nothing', function()
  two_on_line_5()
  local n = deletes()
  local shown = with_select(function() return nil end, function() qf.delete_comment() end)
  assert.length(shown, 1, 'picker shown')
  assert.length(qf.comments(), 2, 'both comments remain')
  assert.equals(deletes(), n, 'no delete logged')
  qf.clear_review()
end)

assert.run_test('delete at cursor: a picked comment deleted meanwhile is reported gone', function()
  local ids = two_on_line_5()
  local n = deletes()
  local printed
  with_select(function(items)
    -- Another change removes the chosen comment while the picker is open
    assert.equals(store.remove(ids[2]), 1, 'removed elsewhere')
    return items[2]
  end, function()
    printed = capture_print(function() qf.delete_comment() end)
  end)
  assert.equals(printed[1], 'Comment no longer exists', 'says so')
  assert.equals(deletes(), n + 1, 'only the other removal logged')
  assert.length(qf.comments(), 1, 'the unpicked comment remains')
  assert.equals(qf.comments()[1].id, ids[1], 'it is the range comment')
  qf.clear_review()
end)

assert.run_test('delete at cursor with one comment deletes it without a picker', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local shown = with_select(function() error('picker shown for one comment') end, function()
    qf.delete_comment()
  end)
  assert.length(shown, 0, 'no picker')
  assert.length(qf.comments(), 0, 'comment deleted')
end)

assert.run_test('delete with an explicit one-line range deletes every overlapping comment', function()
  two_on_line_5()
  local shown = with_select(function() error('picker shown for a range') end, function()
    qf.delete_comment({ 5, 5 })
  end)
  assert.length(shown, 0, 'no picker')
  assert.length(qf.comments(), 0, 'both deleted')
end)

assert.run_test(':ReviewDelete picks one; :5ReviewDelete deletes all on the line', function()
  local ids = two_on_line_5()
  local shown = with_select(function(items) return items[1] end, function()
    vim.cmd('ReviewDelete')
  end)
  assert.length(shown, 1, ':ReviewDelete shows a picker')
  assert.length(qf.comments(), 1, 'one deleted')
  assert.equals(qf.comments()[1].id, ids[2], 'the unpicked one survives')

  two_on_line_5()
  shown = with_select(function() error('picker shown for a range') end, function()
    vim.cmd('5ReviewDelete')
  end)
  assert.length(shown, 0, ':5ReviewDelete shows no picker')
  assert.length(qf.comments(), 0, 'both deleted')
end)

local function same(actual, expected, msg)
  assert.truthy(vim.deep_equal(actual, expected),
    string.format('%s: expected %s, got %s', msg, vim.inspect(expected), vim.inspect(actual)))
end

assert.run_test('a new comment is anchored to a snapshot of its buffer', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 3, 4 }, 'Test comment')
  local c = qf.comments()[1]
  local a = c.anchor
  assert.truthy(type(a.sha) == 'string', 'anchor has a sha')
  assert.equals(vim.fn.filereadable(store.snapshots_dir() .. '/' .. a.sha), 1, 'snapshot file exists')
  same(snapshots.get(a.sha), vim.api.nvim_buf_get_lines(file_buf, 0, -1, false), 'snapshot is the buffer')
  assert.equals(a.lnum, 3, 'anchor lnum')
  assert.equals(a.end_lnum, 4, 'anchor end_lnum')
  same(a.lines, { 'line 3', 'line 4' }, 'lines')
  same(a.before, { 'line 1', 'line 2' }, 'before')
  same(a.after, { 'line 5', 'line 6' }, 'after')
  assert.equals(c.lnum, a.lnum, 'top-level lnum equals the anchor')
  assert.equals(c.end_lnum, a.end_lnum, 'top-level end_lnum equals the anchor')
  same(store.pos(c), { sha = a.sha, lnum = 3, end_lnum = 4, state = 'current' }, 'pos starts at the anchor')
  same(c.pos, store.pos(c), 'comments() carries the same pos')
  local saved = test_helper.saved()[1]
  assert.equals(saved.anchor.sha, a.sha, 'anchor is logged')
  assert.equals(saved.pos, nil, 'pos is not logged')
  qf.clear_review()
end)

assert.run_test('anchor context is cut at the start and end of the file', function()
  qf.clear_review()
  qf.add_comment('NOTE', { 1, 1 }, 'Test comment')
  qf.add_comment('NOTE', { 9, 10 }, 'Test comment')
  local first, last = qf.comments()[1].anchor, qf.comments()[2].anchor
  same(first.before, {}, 'nothing before line 1')
  same(first.after, { 'line 2', 'line 3' }, 'after line 1')
  same(last.before, { 'line 7', 'line 8' }, 'before line 9')
  same(last.after, {}, 'nothing after line 10')
  qf.clear_review()
end)

assert.run_test('anchor lines are capped at 50', function()
  qf.clear_review()
  local long = {}
  for i = 1, 60 do long[i] = 'l' .. i end
  in_scratch('diffview:///no-such-repo/.git/abc123/long.txt', 'nofile', function()
    vim.api.nvim_buf_set_lines(0, 0, -1, false, long)
    qf.add_comment('NOTE', { 2, 60 }, 'Test comment')
  end)
  local a = qf.comments()[1].anchor
  assert.length(a.lines, 50, '50 lines kept')
  assert.equals(a.lines[50], 'l51', 'the first 50 commented lines')
  assert.equals(a.end_lnum, 60, 'the range is not cut')
  qf.clear_review()
end)

assert.run_test('a buffer with unsaved edits is anchored to the buffer, not disk', function()
  qf.clear_review()
  vim.api.nvim_buf_set_lines(file_buf, 2, 3, false, { 'edited line 3' })
  local ok, err = pcall(function()
    qf.add_comment('ISSUE', { 3, 3 }, 'Test comment')
    local a = qf.comments()[1].anchor
    local buffer = vim.api.nvim_buf_get_lines(file_buf, 0, -1, false)
    same(snapshots.get(a.sha), buffer, 'snapshot is the buffer')
    assert.falsy(vim.deep_equal(snapshots.get(a.sha), vim.fn.readfile(abs)), 'snapshot is not the file on disk')
    same(a.lines, { 'edited line 3' }, 'anchor lines are the edited line')
  end)
  vim.cmd('edit!')
  qf.clear_review()
  if not ok then error(err, 0) end
end)

-- The new-comment float (compose.lua's, opened by edit.lua), when it is the
-- current window: its window and buffer
local function new_float()
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf):match('^review://new/') then
    return vim.api.nvim_get_current_win(), buf
  end
end

-- Close any new-comment float left open
local function close_new_floats()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    if name:match('^review://new/') then pcall(vim.api.nvim_win_close, win, true) end
  end
end

-- Press keys in the current window now, as the user would
local function press(k)
  vim.api.nvim_feedkeys(vim.keycode(k), 'x', false)
end

assert.run_test('lines inserted while the float is open leave the anchor on the line as it was', function()
  qf.clear_review()
  local ok, err = pcall(function()
    qf.add_comment('ISSUE', { 5, 5 })
    assert.truthy(new_float(), 'the float opened')
    -- Back to the code, two lines go in above the commented one
    vim.cmd('wincmd p')
    assert.equals(vim.api.nvim_get_current_buf(), file_buf, 'back in the code')
    vim.api.nvim_buf_set_lines(file_buf, 0, 0, false, { 'new a', 'new b' })
    -- The same add again goes back to the open float
    qf.add_comment('ISSUE', { 5, 5 })
    assert.truthy(new_float(), 'the open float is entered')
    test_helper.type_comment('Test comment')
  end)
  close_new_floats()
  local c = ok and qf.comments()[1]
  local pos = c and store.pos(c)
  vim.cmd('edit!')
  if not ok then qf.clear_review(); error(err, 0) end
  local a = c.anchor
  assert.equals(a.lnum, 5, 'anchored at the line it was')
  same(a.lines, { 'line 5' }, 'with the line as it was')
  same(a.before, { 'line 3', 'line 4' }, 'and its neighbours as they were')
  assert.equals(pos.lnum, 7, 'shown two lines lower')
  assert.truthy(pos.state ~= 'outdated', 'and not outdated, was ' .. tostring(pos.state))
  qf.clear_review()
end)

assert.run_test('a closed new-comment float stores no snapshot', function()
  qf.clear_review()
  vim.api.nvim_buf_set_lines(file_buf, 0, 1, false, { 'content no snapshot holds yet' })
  local sha = snapshots.hash(vim.api.nvim_buf_get_lines(file_buf, 0, -1, false))
  assert.equals(snapshots.get(sha), nil, 'no snapshot of it to start')
  local ok, err = pcall(function()
    qf.add_comment('ISSUE', { 2, 2 })
    assert.truthy(new_float(), 'the float opened')
    press('q')
  end)
  close_new_floats()
  vim.cmd('edit!')
  if not ok then error(err, 0) end
  assert.equals(snapshots.get(sha), nil, 'still none after the closed float')
  assert.length(qf.comments(), 0, 'no comment')
  qf.clear_review()
end)

assert.run_test('a snapshot that cannot be saved warns and still adds the comment', function()
  qf.clear_review()
  local put = snapshots.put
  snapshots.put = function() return nil, 'Could not write snapshot' end
  local ok, calls = pcall(capture_notify, function() qf.add_comment('NOTE', { 2, 2 }, 'Test comment') end)
  snapshots.put = put
  if not ok then error(calls, 0) end
  assert.equals(count_level(calls, vim.log.levels.WARN), 1, 'one warning')
  local list = qf.comments()
  assert.length(list, 1, 'comment added')
  assert.equals(list[1].anchor.sha, nil, 'no sha')
  assert.equals(list[1].anchor.lnum, 2, 'anchored by line')
  same(list[1].anchor.lines, { 'line 2' }, 'anchor lines kept')
  qf.clear_review()
end)

local edit_mod = require('review.edit')

-- A float's buffer name: its prefix, the comment id, and a digest of the
-- review (see edit.lua float_name)
local function named_for(buf, prefix, id)
  return vim.api.nvim_buf_get_name(buf):match('^' .. vim.pesc(prefix .. id) .. '@%x+$') ~= nil
end

-- The editor float (compose.lua's, opened by edit.lua), when it is the current window:
-- its window and buffer
local function editor()
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf):match('^review://edit/') then
    return vim.api.nvim_get_current_win(), buf
  end
end

-- Every window showing an editor buffer
local function editor_wins()
  local wins = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    if name:match('^review://edit/') then table.insert(wins, win) end
  end
  return wins
end

-- Close any editor float left open
local function close_editors()
  for _, win in ipairs(editor_wins()) do pcall(vim.api.nvim_win_close, win, true) end
end

-- Type keys into the current window, as the user would, and run them now
local function keys(k)
  vim.api.nvim_feedkeys(vim.keycode(k), 'x', false)
end

local function set_lines(lines)
  local _, buf = editor()
  assert.truthy(buf, 'editor float is current')
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end

-- Run fn; close any editor float it left open, whether or not it failed
local function with_editor(fn)
  local ok, err = pcall(fn)
  close_editors()
  if not ok then error(err, 0) end
end

local function updates()
  return test_helper.log_ops(test_helper.events_path(), 'update')
end

-- The sign text and highlight on a line of the test file
local function sign_on(lnum)
  local marks = vim.api.nvim_buf_get_extmarks(file_buf, utils.get_ns_id(), { lnum - 1, 0 }, { lnum - 1, -1 },
    { details = true })
  for _, m in ipairs(marks) do
    local d = m[4]
    if d and d.sign_text then
      return (d.sign_text:gsub('%s+$', ''):gsub('^%s+', '')), d.sign_hl_group
    end
  end
end

-- Edit the comment on line 5 (one ISSUE 'Test comment'): `lines` into the
-- float, then `save` ('<CR>' or ':w')
local function edit_body_test(save)
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local before = vim.deepcopy(qf.comments()[1])
  local n = #updates()

  with_editor(function()
    qf.edit_comment()
    local win, buf = editor()
    assert.truthy(win, 'editor float entered')
    assert.truthy(named_for(buf, 'review://edit/', before.id), 'named for the comment')
    same(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { 'Test comment' }, 'holds the body')
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ISSUE ', 'titled with the type')
    set_lines({ 'New body' })
    local printed = capture_print(function()
      if save == ':w' then vim.cmd('write') else keys('<CR>') end
    end)
    assert.equals(printed[1], 'Comment edited', 'says so')
    -- After :w the float closes once the write is done (a scheduled close)
    vim.wait(100, function() return not vim.api.nvim_win_is_valid(win) end)
    assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
    assert.equals(vim.api.nvim_get_current_buf(), file_buf, 'back in the file')
  end)

  local c = qf.comments()[1]
  assert.equals(c.body, 'New body', 'body changed')
  assert.equals(c.id, before.id, 'id unchanged')
  assert.equals(c.kind, before.kind, 'kind unchanged')
  assert.equals(c.lnum, before.lnum, 'lnum unchanged')
  assert.equals(c.anchor.sha, before.anchor.sha, 'anchor unchanged')
  same(c.anchor.lines, before.anchor.lines, 'anchor lines unchanged')
  local row = test_helper.picker_rows()[1]
  assert.truthy(row and row.text:find('New body', 1, true), 'picker row updated')

  local ups = updates()
  assert.equals(#ups, n + 1, 'one update logged')
  assert.equals(ups[#ups].id, before.id, 'update names the comment')
  assert.equals(ups[#ups].set.body, 'New body', 'update sets the body')
  assert.equals(ups[#ups].prev.body, 'Test comment', 'update keeps the old body')
  assert.equals(vim.tbl_count(ups[#ups].set), 1, 'update sets only the body')
end

assert.run_test('edit in the float, saved with <CR>: one update; id and anchor unchanged', function()
  edit_body_test('<CR>')
end)

assert.run_test('edit in the float, saved with :w', function()
  edit_body_test(':w')
end)

-- :wq / :x quit the window that is current once the write returns: that must
-- be the float, not the code window it was opened from
for _, cmd in ipairs({ 'wq', 'x' }) do
  assert.run_test(':' .. cmd .. ' in the float saves and closes only the float', function()
    qf.clear_review()
    vim.fn.cursor(5, 1)
    qf.add_comment('ISSUE', nil, 'Test comment')
    local id = qf.comments()[1].id
    local n = #updates()
    local code_win = vim.api.nvim_get_current_win()
    -- A second split, so a quit that lands on the code window cannot exit Neovim
    vim.cmd('split')
    local other_win = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(code_win)
    local function non_floats()
      local count = 0
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(w).relative == '' then count = count + 1 end
      end
      return count
    end
    local before_wins = non_floats()

    local ok, err = pcall(with_editor, function()
      qf.edit_comment()
      local win = editor()
      assert.truthy(win, 'editor float entered')
      set_lines({ 'Quit body' })
      local printed = capture_print(function() vim.cmd(cmd) end)
      vim.wait(100, function() return not vim.api.nvim_win_is_valid(win) end)
      assert.equals(printed[1], 'Comment edited', 'says so')
      assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
      assert.length(editor_wins(), 0, 'no editor left')
      assert.truthy(vim.api.nvim_win_is_valid(code_win), 'code window still open')
      assert.truthy(vim.api.nvim_win_is_valid(other_win), 'other split still open')
      assert.equals(non_floats(), before_wins, 'no other window closed')
      assert.equals(vim.api.nvim_win_get_buf(code_win), file_buf, 'code window still shows the file')
    end)
    if vim.api.nvim_win_is_valid(other_win) and #vim.api.nvim_list_wins() > 1 then
      vim.api.nvim_win_close(other_win, true)
    end
    if vim.api.nvim_win_is_valid(code_win) then vim.api.nvim_set_current_win(code_win) end
    if not ok then error(err, 0) end

    local c = qf.comments()[1]
    assert.equals(c.id, id, 'same comment')
    assert.equals(c.body, 'Quit body', 'body changed')
    local ups = updates()
    assert.equals(#ups, n + 1, 'one update logged')
    assert.equals(ups[#ups].set.body, 'Quit body', 'update sets the body')
  end)
end

assert.run_test('q after changing the text closes the float, logs nothing and keeps the text', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local n = #updates()
  for _, cancel in ipairs({ 'q', '<Esc>' }) do
    vim.fn.setreg('"', '')
    local calls
    with_editor(function()
      qf.edit_comment()
      local win = editor()
      set_lines({ 'Thrown away ' .. cancel })
      calls = capture_notify(function() keys(cancel) end)
      assert.falsy(vim.api.nvim_win_is_valid(win), cancel .. ' closed the float')
      assert.length(editor_wins(), 0, 'no editor left')
    end)
    assert.equals(qf.comments()[1].body, 'Test comment', 'body unchanged')
    assert.equals(#updates(), n, 'no update logged')
    assert.length(calls, 1, cancel .. ': one warning: ' .. vim.inspect(calls))
    assert.equals(calls[1].msg,
      'review: the comment was not edited (cancelled); the text is in register "', cancel .. ': says so')
    assert.equals(calls[1].level, vim.log.levels.WARN, cancel .. ': a warning')
    assert.equals(vim.fn.getreg('"'), 'Thrown away ' .. cancel, cancel .. ': text in register "')
  end
end)

assert.run_test(':q! in the float after changing the text keeps the text', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local n = #updates()
  vim.fn.setreg('"', '')
  local calls
  with_editor(function()
    qf.edit_comment()
    local win = editor()
    set_lines({ 'Quit hard' })
    calls = capture_notify(function() vim.cmd('q!') end)
    assert.falsy(vim.api.nvim_win_is_valid(win), ':q! closed the float')
  end)
  assert.equals(#updates(), n, 'no update logged')
  assert.length(calls, 1, 'one warning: ' .. vim.inspect(calls))
  assert.equals(calls[1].msg, 'review: the comment was not edited (cancelled); the text is in register "', 'says so')
  assert.equals(vim.fn.getreg('"'), 'Quit hard', 'text in register "')
end)

assert.run_test('closing the float warns of nothing without changed text', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')

  -- Closed without a change, or after trailing blank lines were added
  for _, change in ipairs({ false, true }) do
    local calls = capture_notify(function()
      with_editor(function()
        qf.edit_comment()
        if change then set_lines({ 'Test comment', '', '  ' }) end
        keys('q')
      end)
    end)
    assert.length(calls, 0, 'unchanged text (blank lines ' .. tostring(change) .. '): ' .. vim.inspect(calls))
  end

  -- Closed after a successful :w of text with trailing blank lines
  local calls = capture_notify(function()
    with_editor(function()
      qf.edit_comment()
      local win = editor()
      set_lines({ 'Saved text', '', '' })
      vim.cmd('write')
      vim.wait(100, function() return not vim.api.nvim_win_is_valid(win) end)
      assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
    end)
  end)
  assert.length(calls, 0, 'after a save: ' .. vim.inspect(calls))
  assert.equals(qf.comments()[1].body, 'Saved text', 'saved')
end)

assert.run_test('closing the float after a refused save warns only of the refusal', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local calls
  with_editor(function()
    qf.edit_comment()
    local win = editor()
    set_lines({ 'Refused text' })
    local real_edit = store.edit
    store.edit = function() return nil, 'refused' end
    local ok, err = pcall(function()
      calls = capture_notify(function()
        keys('<CR>')
        assert.truthy(vim.api.nvim_win_is_valid(win), 'float stays open')
        keys('q')
      end)
    end)
    store.edit = real_edit
    if not ok then error(err, 0) end
    assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
  end)
  assert.length(calls, 1, 'one warning: ' .. vim.inspect(calls))
  assert.equals(calls[1].msg, 'review: the comment was not edited (refused); the text is in register "', 'the refusal')
end)

assert.run_test('saving unchanged text closes the float silently and logs nothing', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local n = #updates()
  with_editor(function()
    qf.edit_comment()
    local win = editor()
    local printed = capture_print(function() keys('<CR>') end)
    assert.length(printed, 0, 'nothing said')
    assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
  end)
  assert.equals(#updates(), n, 'no update logged')
end)

assert.run_test('a multi-line body is edited as lines; unchanged save keeps its breaks', function()
  qf.clear_review()
  local body = 'first line\nsecond \\ line\n\nfourth'
  store.add({ filename = vim.fn.expand('%:p'), lnum = 5, end_lnum = 5, kind = 'note', body = body })
  vim.fn.cursor(5, 1)
  local n = #updates()
  with_editor(function()
    qf.edit_comment()
    local win, buf = editor()
    same(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { 'first line', 'second \\ line', '', 'fourth' },
      'one buffer line per line, backslashes as they are')
    assert.equals(vim.api.nvim_win_get_height(win), 4, 'as tall as the body')
    keys('<CR>')
    assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
  end)
  assert.equals(#updates(), n, 'no update logged')
  assert.equals(qf.comments()[1].body, body, 'body intact')

  -- Trailing blank lines are dropped; a new line is a real edit
  with_editor(function()
    qf.edit_comment()
    set_lines({ 'a', 'b', '', '  ', '' })
    keys('<CR>')
  end)
  assert.equals(#updates(), n + 1, 'one update logged')
  assert.equals(qf.comments()[1].body, 'a\nb', 'lines joined with breaks, trailing blanks dropped')
end)

assert.run_test('cycling the type in the float saves it with the body in one update', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local types = utils.get_comment_types()
  assert.equals(types[1], 'issue', 'issue is the first type')
  local cycle_before = edit_mod.current_cycle_type()
  local n = #updates()

  with_editor(function()
    qf.edit_comment()
    local win = editor()
    assert.truthy(vim.api.nvim_win_get_config(win).footer[1][1]:find('+/- type', 1, true), 'footer names the keys')
    keys('+')
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ' .. types[2]:upper() .. ' ', 'retitled')
    assert.equals(vim.api.nvim_win_get_config(win).relative, 'win', 'still anchored where it opened')
    keys('+')
    keys('-')
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ' .. types[2]:upper() .. ' ', 'back one')
    assert.equals(edit_mod.current_cycle_type(), cycle_before, 'the add cycle is untouched')
    set_lines({ 'Now a suggestion' })
    keys('<CR>')
    assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')
  end)

  local ups = updates()
  assert.equals(#ups, n + 1, 'one update logged')
  same(ups[#ups].set, { body = 'Now a suggestion', kind = types[2] }, 'sets body and kind')
  same(ups[#ups].prev, { body = 'Test comment', kind = 'issue' }, 'keeps the old ones')
  local c = store.get(id)
  assert.equals(c.kind, types[2], 'kind changed')
  assert.equals(edit_mod.current_cycle_type(), cycle_before, 'the add cycle is still untouched')

  local text, hl = sign_on(5)
  assert.equals(text, 'S', 'sign shows the new type')
  assert.equals(hl, 'DiagnosticWarn', 'sign highlight of the new type')
  local row_text = test_helper.picker_rows()[1].text
  assert.truthy(vim.startswith(row_text, '[' .. types[2]:upper()), 'picker row type changed: ' .. row_text)

  -- The type alone
  with_editor(function()
    qf.edit_comment()
    keys('-')
    keys('<CR>')
  end)
  ups = updates()
  assert.equals(#ups, n + 2, 'second update logged')
  same(ups[#ups].set, { kind = 'issue' }, 'sets only the kind')
  same(ups[#ups].prev, { kind = types[2] }, 'previous kind kept')
end)

assert.run_test('an emptied float is not saved and stays open', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local n = #updates()
  with_editor(function()
    qf.edit_comment()
    local win = editor()
    set_lines({ '', '   ' })
    local printed = capture_print(function() keys('<CR>') end)
    assert.equals(printed[1], 'Comment text is empty (q to cancel)', 'says so')
    assert.truthy(vim.api.nvim_win_is_valid(win), 'float still open')
    assert.equals(vim.api.nvim_get_current_win(), win, 'still in it')
  end)
  assert.equals(#updates(), n, 'no update logged')
  assert.equals(qf.comments()[1].body, 'Test comment', 'body unchanged')
end)

assert.run_test('editing while the view float is open replaces it with the editor', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local file_win = vim.api.nvim_get_current_win()
  with_editor(function()
    qf.view_comment()
    local floats = vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end,
      vim.api.nvim_list_wins())
    assert.length(floats, 1, 'view float open')
    qf.edit_comment()
    floats = vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end,
      vim.api.nvim_list_wins())
    assert.length(floats, 1, 'only one float')
    local win, buf = editor()
    assert.equals(floats[1], win, 'it is the editor, and current')
    assert.truthy(named_for(buf, 'review://edit/', id), 'for the comment')
    same(vim.api.nvim_get_autocmds({ group = 'ReviewFloat' }), {}, 'view float handler removed')

    -- Editing it again while it is open goes back to it
    vim.api.nvim_set_current_win(file_win)
    qf.edit_comment()
    assert.equals(vim.api.nvim_get_current_win(), win, 'back in the same editor')
    assert.length(editor_wins(), 1, 'still one editor')
  end)
end)

assert.run_test('a failed save keeps the float open and the text in register "', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local n = #updates()
  local original = store.edit
  store.edit = function() return nil, 'disk full' end
  local ok, err = pcall(with_editor, function()
    qf.edit_comment()
    local win, buf = editor()
    set_lines({ 'kept', 'here' })
    local calls = capture_notify(function() keys('<CR>') end)
    assert.equals(count_level(calls, vim.log.levels.WARN), 1, 'one warning')
    assert.truthy(calls[1].msg:find('was not edited (disk full)', 1, true), 'gives the reason')
    assert.truthy(vim.api.nvim_win_is_valid(win), 'float still open')
    same(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { 'kept', 'here' }, 'text still there')
    assert.equals(vim.fn.getreg('"'), 'kept\nhere', 'text in register "')
  end)
  store.edit = original
  if not ok then error(err, 0) end
  assert.equals(#updates(), n, 'no update logged')
end)

assert.run_test('the type keys follow the cycle keymaps; one set to false is not mapped', function()
  local config = require('review.config')
  local keymaps = config.options.keymaps
  local saved_next = keymaps.cycle_next
  local ok, err = pcall(function()
    qf.clear_review()
    vim.fn.cursor(5, 1)
    qf.add_comment('ISSUE', nil, 'Test comment')
    keymaps.cycle_next = false
    with_editor(function()
      qf.edit_comment()
      local win, buf = editor()
      local footer = vim.api.nvim_win_get_config(win).footer[1][1]
      assert.falsy(footer:find('+', 1, true), 'no + in the footer')
      assert.truthy(footer:find('- type', 1, true), '- still named')
      local lhs = {}
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do lhs[m.lhs] = true end
      assert.falsy(lhs['+'], 'no buffer-local +')
      assert.truthy(lhs['-'], 'buffer-local -')
    end)
  end)
  keymaps.cycle_next = saved_next
  if not ok then error(err, 0) end
end)

assert.run_test('a type no longer configured is shown as-is; + goes to the first, - to the last', function()
  qf.clear_review()
  store.add({ filename = vim.fn.expand('%:p'), lnum = 5, end_lnum = 5, kind = 'nit', body = 'old type' })
  local types = utils.get_comment_types()
  local ok, err = pcall(function()
    vim.fn.cursor(5, 1)
    with_editor(function()
      qf.edit_comment()
      local win = editor()
      assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' NIT ', 'shown as it is')
      keys('+')
      assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ' .. types[1]:upper() .. ' ', '+ to the first')
    end)
    with_editor(function()
      qf.edit_comment()
      local win = editor()
      keys('-')
      assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ' .. types[#types]:upper() .. ' ', '- to the last')
    end)
    -- Its text can still be saved, keeping the type
    local n = #updates()
    with_editor(function()
      qf.edit_comment()
      set_lines({ 'new text' })
      keys('<CR>')
    end)
    local ups = updates()
    assert.equals(#ups, n + 1, 'one update logged')
    same(ups[#ups].set, { body = 'new text' }, 'only the body')
  end)
  if not ok then error(err, 0) end
  local c = qf.comments()[1]
  assert.equals(c.kind, 'nit', 'type kept')
end)

assert.run_test('store.edit: kind alone, with the body, unchanged, unknown and non-string', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local n = #updates()

  assert.equals(store.edit(id, 'Test comment', 'NOTE'), 'edited', 'kind alone')
  local ups = updates()
  assert.equals(#ups, n + 1, 'one update')
  same(ups[#ups].set, { kind = 'note' }, 'kind stored lowercase, body not set')
  same(ups[#ups].prev, { kind = 'issue' }, 'previous kind')

  assert.equals(store.edit(id, 'Both', 'suggestion'), 'edited', 'body and kind')
  ups = updates()
  assert.equals(#ups, n + 2, 'one more update')
  same(ups[#ups].set, { body = 'Both', kind = 'suggestion' }, 'both in one event')

  assert.equals(store.edit(id, 'Both', 'suggestion'), 'unchanged', 'same body and kind')
  assert.equals(store.edit(id, 'Both'), 'unchanged', 'same body, no kind')
  assert.equals(#updates(), n + 2, 'nothing logged')

  assert.equals(store.edit(id, 'Other', 'nonsense'), nil, 'unknown new kind refused')
  local okc, res = pcall(store.edit, id, 'Other', 42)
  assert.truthy(okc, 'non-string kind does not throw')
  assert.equals(res, nil, 'non-string kind refused')
  assert.equals(#updates(), n + 2, 'nothing logged')
  assert.equals(store.get(id).body, 'Both', 'body unchanged by refused edits')
  assert.equals(store.edit('no-such-id', 'x', 'note'), 'missing', 'missing comment')
end)

assert.run_test('edit on the middle line of a range comment', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 2, 6 }, 'Test comment')
  vim.fn.cursor(4, 1)
  with_editor(function()
    qf.edit_comment()
    set_lines({ 'Ranged' })
    keys('<CR>')
  end)
  assert.equals(qf.comments()[1].body, 'Ranged', 'range comment edited')
end)

assert.run_test('edit on a line with no comment opens nothing and logs nothing', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local n = #updates()
  vim.fn.cursor(8, 1)
  with_editor(function()
    local printed = capture_print(function() qf.edit_comment() end)
    assert.length(editor_wins(), 0, 'no editor')
    assert.equals(printed[1], 'No comment on this line', 'says so')
  end)
  assert.equals(#updates(), n, 'no update logged')
end)

assert.run_test('a comment hidden in a diff buffer: view, edit and delete say so', function()
  qf.clear_review()
  local diff_name = 'diffview:///no-such-repo/.git/abc123/test_file.txt'
  -- A legacy comment: no anchor snapshot, so no diff buffer shows it
  store.add({ filename = '/no-such-repo/test_file.txt', lnum = 2, end_lnum = 2, kind = 'note', body = 'legacy' })
  local miss = 'No comment on this line (diff buffer shows another revision)'
  in_scratch(diff_name, 'nofile', function()
    vim.fn.cursor(2, 1)
    local printed
    printed = capture_print(function() qf.view_comment() end)
    assert.equals(printed[1], miss, 'view says so')
    with_editor(function()
      printed = capture_print(function() qf.edit_comment() end)
      assert.length(editor_wins(), 0, 'edit: no editor')
    end)
    assert.equals(printed[1], miss, 'edit says so')
    printed = capture_print(function() qf.delete_comment() end)
    assert.equals(printed[1], miss, 'delete says so')
  end)
  assert.length(qf.comments(), 1, 'comment still there')
  assert.equals(qf.comments()[1].body, 'legacy', 'body unchanged')

  -- A diff buffer for a file with no comments: the usual message
  qf.clear_review()
  in_scratch(diff_name, 'nofile', function()
    vim.fn.cursor(2, 1)
    local printed = capture_print(function() qf.view_comment() end)
    assert.equals(printed[1], 'No comment on this line', 'generic message')
  end)
end)

assert.run_test('edit with overlapping comments edits only the chosen one', function()
  qf.clear_review()
  qf.add_comment('ISSUE', { 2, 6 }, 'Test comment')
  vim.fn.cursor(4, 1)
  qf.add_comment('NOTE', nil, 'Test comment')
  local original = vim.ui.select
  local offered
  vim.ui.select = function(items, opts, on_choice)
    offered = vim.tbl_map(opts.format_item, items)
    on_choice(items[2])
  end
  local ok, err = pcall(with_editor, function()
    qf.edit_comment()
    local win = editor()
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' NOTE ', 'the chosen comment\'s type')
    set_lines({ 'Chosen' })
    keys('<CR>')
  end)
  vim.ui.select = original
  if not ok then error(err, 0) end

  assert.length(offered, 2, 'both comments offered')
  assert.truthy(offered[1]:find('ISSUE', 1, true), 'range comment first (starts earlier)')
  local by_kind = {}
  for _, c in ipairs(qf.comments()) do by_kind[c.kind] = c.body end
  assert.equals(by_kind.note, 'Chosen', 'chosen comment edited')
  assert.equals(by_kind.issue, 'Test comment', 'other comment unchanged')
end)

-- Run fn with vim.ui.select cancelling every picker; returns each picker
-- shown as { prompt = its title, rows = its format_item rows }
local function cancelled_pickers(fn)
  local pickers = {}
  local original = vim.ui.select
  vim.ui.select = function(items, opts, on_choice)
    table.insert(pickers, { prompt = opts.prompt, rows = vim.tbl_map(opts.format_item, items) })
    on_choice(nil)
  end
  local ok, err = pcall(with_editor, fn)
  vim.ui.select = original
  if not ok then error(err, 0) end
  return pickers
end

-- Two comments covering line 5: a range ISSUE starting earlier, then a NOTE
-- whose body has two lines
local function two_on_line_5_one_multiline()
  qf.clear_review()
  qf.add_comment('ISSUE', { 3, 6 }, 'Test comment')
  store.add({
    filename = vim.fn.expand('%:p'),
    lnum = 5,
    end_lnum = 5,
    kind = 'note',
    body = 'first line\nsecond line'
  })
  vim.fn.cursor(5, 1)
end

assert.run_test('the delete and edit pickers are titled for what they do', function()
  two_on_line_5_one_multiline()
  local pickers = cancelled_pickers(function()
    qf.delete_comment()
    qf.edit_comment()
  end)
  assert.length(pickers, 2, 'one picker each')
  assert.equals(pickers[1].prompt, 'Delete which comment?', 'delete picker title')
  assert.equals(pickers[2].prompt, 'Edit which comment?', 'edit picker title')
  assert.length(qf.comments(), 2, 'cancelling deleted nothing')
  assert.length(editor_wins(), 0, 'cancelling opened no editor')
  qf.clear_review()
end)

assert.run_test('a picker row is the first line only of a multi-line comment', function()
  two_on_line_5_one_multiline()
  local pickers = cancelled_pickers(function()
    qf.delete_comment()
    qf.edit_comment()
  end)
  assert.length(pickers, 2, 'one picker each')
  for i, name in ipairs({ 'delete', 'edit' }) do
    local rows = pickers[i].rows
    assert.length(rows, 2, name .. ': both comments offered')
    assert.truthy(rows[1]:find('ISSUE', 1, true), name .. ': range comment first (starts earlier)')
    assert.equals(rows[2], '[NOTE] first line', name .. ': the first line only')
  end
  qf.clear_review()
end)

local function replies()
  return test_helper.log_ops(test_helper.events_path(), 'reply')
end

-- A comment's turns as "author:kind:text", in order
local function turn_list(c)
  return table.concat(vim.tbl_map(function(t)
    return t.author .. ':' .. t.kind .. ':' .. tostring(t.text)
  end, store.turns(c)), ' ')
end

assert.run_test('respond adds an agent turn; a second one keeps the first', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local before = vim.deepcopy(qf.comments()[1])
  local n, nups = #replies(), #updates()

  assert.equals(store.respond(before.id, 'Will fix'), 'responded', 'first response')
  local c = store.get(before.id)
  assert.equals(turn_list(c), 'agent:reply:Will fix', 'one agent turn')
  assert.equals(store.last_agent_text(c), 'Will fix', 'the newest answer')
  assert.equals(c.response, nil, 'no response field written')
  assert.equals(c.body, before.body, 'body unchanged')
  assert.equals(c.kind, before.kind, 'kind unchanged')
  assert.equals(c.lnum, before.lnum, 'lnum unchanged')
  assert.equals(c.anchor.sha, before.anchor.sha, 'anchor unchanged')
  local evs = replies()
  assert.equals(#evs, n + 1, 'one reply logged')
  local ev = evs[#evs]
  assert.equals(ev.id, before.id, 'the reply names the comment')
  assert.equals(ev.author, 'agent', 'by the agent')
  assert.equals(ev.kind, 'reply', 'a reply')
  assert.equals(ev.text, 'Will fix', 'with the text')
  local turn = store.turns(c)[1]
  assert.equals(turn.eid, ev.eid, 'the turn takes the event\'s eid')
  assert.equals(turn.ts, ev.ts, 'and its ts')

  -- Read between the two responds: the store must not hand out a stale view
  assert.equals(store.respond(before.id, 'Fixed'), 'responded', 'second response')
  local c2 = store.get(before.id)
  assert.equals(turn_list(c2), 'agent:reply:Will fix agent:reply:Fixed', 'both turns, in order')
  assert.equals(store.last_agent_text(c2), 'Fixed', 'the newest answer is the second')
  assert.equals(turn_list(c), 'agent:reply:Will fix', 'the record read before is not changed')
  assert.equals(#replies(), n + 2, 'second reply logged')
  assert.equals(#updates(), nups, 'no update logged')
end)

assert.run_test('respond: the same text adds a turn; unknown id or bad text logs nothing', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'ok'), 'responded', 'first response')
  assert.equals(store.respond(id, 'ok'), 'responded', 'the same response again')
  assert.equals(turn_list(store.get(id)), 'agent:reply:ok agent:reply:ok', 'two turns with the same text')
  local n, nups = #replies(), #updates()
  assert.equals(store.respond('ffffffffffffffff', 'ok'), 'missing', 'unknown id')
  assert.equals(store.respond(id, ''), nil, 'empty text refused')
  assert.equals(store.respond(id, 42), nil, 'non-string text refused')
  assert.equals(store.respond(id, nil), nil, 'nil text refused')
  assert.equals(#replies(), n, 'no reply logged')
  assert.equals(#updates(), nups, 'no update logged')
  assert.equals(turn_list(store.get(id)), 'agent:reply:ok agent:reply:ok', 'turns unchanged')
end)

assert.run_test('respond: a multi-line response round-trips', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local text = 'first line\nsecond | Response: line\n'
  assert.equals(store.respond(id, text), 'responded', 'responded')
  assert.equals(store.last_agent_text(store.get(id)), text, 'response as given')
  assert.equals(store.reload(), true, 'journal replays')
  assert.equals(store.last_agent_text(store.get(id)), text, 'response survives a full replay')
  assert.length(store.turns(store.get(id)), 1, 'as one turn')
end)

assert.run_test('approve cycle: any turn after a user approve ends the approval', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local n = #replies()
  local function approved() return store.is_approved(store.get(id)) end

  assert.equals(approved(), false, 'not approved to begin with')
  assert.equals(store.respond(id, 'Will fix'), 'responded', 'respond')
  assert.equals(approved(), false, 'an answer is not an approval')
  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'replied', 'approve')
  assert.equals(approved(), true, 'approved')
  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'unchanged', 'approving an approved comment')
  assert.equals(#replies(), n + 2, 'which writes nothing')
  assert.equals(store.respond(id, 'Fixed another way'), 'responded', 'respond again')
  assert.equals(approved(), false, 'a later answer ends the approval')
  assert.equals(store.set_approve(id, false), 'unchanged', 'nothing to take back')
  assert.equals(#replies(), n + 3, 'which writes nothing')
  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'replied', 'approve again')
  assert.equals(approved(), true, 'approved again')
  assert.equals(store.set_approve(id, false), 'replied', 'unapprove')
  assert.equals(approved(), false, 'not approved')
  assert.equals(store.set_approve(id, false), 'unchanged', 'unapproving twice')
  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'replied', 'approving again after taking it back needs no new answer')
  assert.equals(approved(), true, 'approved once more')

  local evs = vim.list_slice(replies(), n + 1)
  local got = vim.tbl_map(function(ev)
    assert.equals(ev.id, id, 'the event names the comment')
    return ev.author .. ':' .. ev.kind
  end, evs)
  assert.equals(table.concat(got, ' '),
    'agent:reply user:approve agent:reply user:approve user:unapprove user:approve',
    'the journal holds every one of these events, in order')
  assert.equals(turn_list(store.get(id)),
    'agent:reply:Will fix user:approve:nil agent:reply:Fixed another way user:approve:nil user:unapprove:nil'
      .. ' user:approve:nil',
    'and the comment every turn')
  for _, c in ipairs(store.all()) do assert.equals(c.approved, nil, 'no approved field on a record') end
  assert.equals(store.reload(), true, 'journal replays')
  assert.equals(approved(), true, 'the same after a full replay')
end)

assert.run_test('approve: no agent turn returns no_reply and writes nothing', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local n = #replies()
  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'no_reply', 'nothing to approve')
  assert.equals(store.set_approve(id, false), 'unchanged', 'nothing to take back')
  assert.equals(store.set_approve('ffffffffffffffff', true), 'missing', 'unknown id')
  assert.equals(store.set_approve('ffffffffffffffff', false), 'missing', 'unknown id, off')
  assert.equals(#replies(), n, 'no reply event written')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  assert.equals(turn_list(store.get(id)), '', 'no turn')
end)

assert.run_test('approve: a record with only a legacy response can be approved', function()
  qf.clear_review()
  local file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p')
  assert.truthy(store.add({ filename = file, lnum = 2, kind = 'note', body = 'old', response = 'r' }), 'seeded')
  local c = store.all()[1]
  assert.equals(turn_list(c), 'agent:reply:r', 'the legacy response is its one turn')
  assert.equals(store.is_approved(c), false, 'not approved yet')
  assert.equals(store.set_approve(c.id, true, store.fingerprint(store.get(c.id))), 'replied', 'approved')
  c = store.get(c.id)
  assert.equals(store.is_approved(c), true, 'approved')
  assert.equals(turn_list(c), 'agent:reply:r user:approve:nil', 'the approve follows the legacy turn')
  assert.equals(c.response, 'r', 'the legacy response is kept')
  qf.clear_review()
end)

assert.run_test('approve: a line turns ReviewApproved once all its comments are approved', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  qf.add_comment('NOTE', nil, 'Test comment')
  local a, b = qf.comments()[1].id, qf.comments()[2].id
  local _, hl = sign_on(5)
  assert.equals(hl, 'DiagnosticError', 'the type highlight to begin with')

  assert.equals(store.respond(a, 'done'), 'responded', 'answered a')
  assert.equals(store.respond(b, 'done'), 'responded', 'answered b')
  assert.equals(store.set_approve(a, true, store.fingerprint(store.get(a))), 'replied', 'approved a')
  _, hl = sign_on(5)
  assert.equals(hl, 'DiagnosticError', 'one open comment keeps the type highlight')

  assert.equals(store.set_approve(b, true, store.fingerprint(store.get(b))), 'replied', 'approved b')
  _, hl = sign_on(5)
  assert.equals(hl, utils.APPROVED_HL, 'every comment approved')
  assert.equals(vim.api.nvim_get_hl(0, { name = utils.APPROVED_HL }).link, 'DiagnosticOk', 'linked to DiagnosticOk')

  assert.equals(store.set_approve(b, false), 'replied', 'unapproved b')
  _, hl = sign_on(5)
  assert.equals(hl, 'DiagnosticError', 'back to the type highlight')
  qf.clear_review()
end)

-- Run :ReviewApprove with vim.ui.select answering with choose(items) (it
-- may change the review first, as a slow picker would let happen).
-- Returns the notifies, and each picker shown as { prompt, rows }
local function review_approve(choose)
  local pickers = {}
  local original = vim.ui.select
  vim.ui.select = function(items, opts, on_choice)
    table.insert(pickers, { prompt = opts.prompt, rows = vim.tbl_map(opts.format_item, items) })
    on_choice(choose and choose(items))
  end
  local ok, calls = pcall(capture_notify, function() vim.cmd('ReviewApprove') end)
  vim.ui.select = original
  if not ok then error(calls, 0) end
  return calls, pickers
end

local APPROVAL_UNCHANGED = 'review: the approval was not changed'
local APPROVAL_UNOPENED = 'review: open the comment (:ReviewView) to read it before approving'
local APPROVAL_CHANGED = 'review: the comment changed since you opened it; open it again to approve'

-- Read the comments on the cursor line as :ReviewView shows them
local function open_here()
  vim.cmd('ReviewView')
  require('review.jump').close_float()
end

assert.run_test(':ReviewApprove approves the agent\'s last reply, then takes it back', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'Will fix'), 'responded', 'respond')
  vim.fn.cursor(5, 1)
  open_here()

  local calls, pickers = review_approve()
  assert.length(pickers, 0, 'one comment: no picker')
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, 'approved', 'says approved')
  assert.truthy(calls[1].level ~= vim.log.levels.WARN, 'not a warning')
  assert.equals(store.is_approved(store.get(id)), true, 'the comment is approved')

  calls = review_approve()
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, 'unapproved', 'says unapproved')
  assert.equals(store.is_approved(store.get(id)), false, 'the comment is not approved')
  assert.equals(turn_list(store.get(id)), 'agent:reply:Will fix user:approve:nil user:unapprove:nil', 'the turns')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove on a comment with no agent reply says so and writes nothing', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local n = #replies()
  open_here()
  local calls = review_approve()
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, 'no reply to approve', 'says there is no reply')
  assert.equals(#replies(), n, 'no reply event written')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove with two comments on the line shows their states and changes only the chosen one', function()
  local ids = two_on_line_5()
  for _, id in ipairs(ids) do assert.equals(store.respond(id, 'Done'), 'responded', 'respond') end
  assert.equals(store.set_approve(ids[1], true, store.fingerprint(store.get(ids[1]))), 'replied', 'the first is approved')
  vim.fn.cursor(5, 1)
  open_here()

  local calls, pickers = review_approve(function(items) return items[2] end)
  assert.length(pickers, 1, 'one picker')
  assert.equals(pickers[1].prompt, 'Approve/unapprove which comment?', 'the title')
  assert.equals(pickers[1].rows[1], '[ISSUE:L3-6] Test comment (approved)', 'the approved row')
  assert.equals(pickers[1].rows[2], '[NOTE] Test comment (awaiting approval)', 'the awaiting row')
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, 'approved', 'says approved')
  assert.equals(store.is_approved(store.get(ids[2])), true, 'the chosen comment is approved')
  assert.equals(turn_list(store.get(ids[1])), 'agent:reply:Done user:approve:nil', 'the other is as it was')

    -- A comment with no reply says so in its row; cancelling changes nothing
    qf.add_comment('QUESTION', nil, 'Test comment')
    vim.fn.cursor(5, 1)
    local n = #replies()
    calls, pickers = review_approve(function() return nil end)
    assert.equals(pickers[1].rows[3], '[QUESTION] Test comment (no reply)', 'the no-reply row')
    assert.length(calls, 0, 'a cancelled picker says nothing')
    assert.equals(#replies(), n, 'and writes nothing')
    qf.clear_review()
  end)

assert.run_test(':ReviewApprove does not approve a reply that came in while the picker was open', function()
  local ids = two_on_line_5()
  for _, id in ipairs(ids) do assert.equals(store.respond(id, 'Done'), 'responded', 'respond') end
  assert.equals(store.set_approve(ids[1], true, store.fingerprint(store.get(ids[1]))), 'replied', 'the first is approved')
  vim.fn.cursor(5, 1)
  open_here()

  local calls, pickers = review_approve(function(items)
    assert.equals(store.respond(ids[1], 'Did it another way'), 'responded', 'the agent replies meanwhile')
    return items[1]
  end)
  assert.equals(pickers[1].rows[1], '[ISSUE:L3-6] Test comment (approved)', 'the row showed approved')
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, APPROVAL_UNCHANGED, 'the warning')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
  assert.equals(store.is_approved(store.get(ids[1])), false, 'the unread reply is not approved')
  assert.equals(turn_list(store.get(ids[1])), 'agent:reply:Done user:approve:nil agent:reply:Did it another way',
    'no turn added')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove warns when the store refuses the change', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'Will fix'), 'responded', 'respond')
  vim.fn.cursor(5, 1)
  open_here()
  local n = #replies()
  local original = store.set_approve
  local asked
  store.set_approve = function(...) asked = { ... } return nil, 'the review could not be read' end
  local ok, calls = pcall(review_approve)
  store.set_approve = original
  if not ok then error(calls, 0) end
  assert.equals(asked[1], id, 'the store was asked about this comment')
  assert.equals(asked[2], true, 'to approve it')
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, APPROVAL_UNCHANGED, 'the warning')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
  assert.equals(#replies(), n, 'no reply event written')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  qf.clear_review()
end)

-- A comment on line 5 answered by the agent, the cursor on it
local function answered_on_line_5(text)
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, text or 'Will fix'), 'responded', 'respond')
  vim.fn.cursor(5, 1)
  return id
end

assert.run_test(':ReviewApprove of a comment never opened says to open it and writes nothing', function()
  local id = answered_on_line_5()
  local n = #replies()
  local calls = review_approve()
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, APPROVAL_UNOPENED, 'the first message')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
  assert.equals(#replies(), n, 'no event written')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove does not approve a reply that a sync loaded after the comment was opened', function()
  local id = answered_on_line_5('Will fix')
  open_here()
  assert.equals(store.respond(id, 'Fixed another way'), 'responded', 'the agent replies after the float')
  local n = #replies()
  local calls = review_approve()
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, APPROVAL_CHANGED, 'the second message')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
  assert.equals(#replies(), n, 'no event written')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  open_here()
  calls = review_approve()
  assert.equals(calls[1].msg, 'approved', 'approved once opened again')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove does not approve a reply that landed while a two-comment picker was open', function()
  local ids = two_on_line_5()
  for _, id in ipairs(ids) do assert.equals(store.respond(id, 'Done'), 'responded', 'respond') end
  vim.fn.cursor(5, 1)
  open_here()
  local n = #replies()
  local calls = review_approve(function(items)
    assert.equals(store.respond(ids[2], 'Did it another way'), 'responded', 'the agent replies meanwhile')
    return items[2]
  end)
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, APPROVAL_CHANGED, 'the second message')
  assert.equals(#replies(), n + 1, 'only the agent reply written')
  assert.equals(store.is_approved(store.get(ids[2])), false, 'not approved')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove does not approve a comment whose line was edited after it was opened', function()
  local id = answered_on_line_5()
  vim.api.nvim_set_current_buf(file_buf)
  open_here()
  local before = vim.api.nvim_buf_get_lines(file_buf, 0, -1, false)
  vim.api.nvim_buf_set_lines(file_buf, 4, 5, false, { 'line 5 rewritten' })
  local n = #replies()
  local calls = review_approve()
  vim.api.nvim_buf_set_lines(file_buf, 0, -1, false, before)
  vim.bo[file_buf].modified = false
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].msg, APPROVAL_CHANGED, 'the second message')
  assert.equals(#replies(), n, 'no event written')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  qf.clear_review()
end)

assert.run_test(':ReviewApprove: your own approve and withdraw keep the comment read', function()
  local id = answered_on_line_5()
  open_here()
  local msgs = {}
  for _ = 1, 3 do table.insert(msgs, review_approve()[1].msg) end
  assert.equals(table.concat(msgs, ','), 'approved,unapproved,approved', 'toggled with no reopening')
  assert.equals(store.is_approved(store.get(id)), true, 'approved')
  qf.clear_review()
end)

assert.run_test('store.reply of an approve needs the comment\'s current fingerprint', function()
  local id = answered_on_line_5()
  local n = #replies()
  assert.equals(store.reply(id, 'user', 'approve'), 'changed', 'no seen')
  local stale = store.fingerprint(store.get(id))
  assert.equals(store.respond(id, 'Changed my mind'), 'responded', 'the thread changes')
  n = n + 1
  assert.equals(store.reply(id, 'user', 'approve', nil, stale), 'changed', 'a stale seen')
  assert.equals(#replies(), n, 'nothing written')
  local seen = store.fingerprint(store.get(id))
  local res, after = store.reply(id, 'user', 'approve', nil, seen)
  assert.equals(res, 'replied', 'the current seen')
  assert.equals(after, store.fingerprint(store.get(id)), 'the fingerprint after the write')
  assert.equals(store.set_approve(id, false, after), 'replied', 'withdrawn')
  assert.equals(select(2, store.set_approve(id, true, store.fingerprint(store.get(id)))),
    store.fingerprint(store.get(id)), 'approve again returns its own')
  assert.equals(store.set_approve(id, true, stale), 'changed', 'a stale seen on an approve')
  qf.clear_review()
end)

-- The reply float (compose.lua's, opened by edit.reply), when it is the
-- current window: its window and buffer
local function reply_float()
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf):match('^review://reply/') then
    return vim.api.nvim_get_current_win(), buf
  end
end

-- Every open float window
local function reply_floats()
  return vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end,
    vim.api.nvim_list_wins())
end

-- Run fn; close every float it left open, whether or not it failed
local function with_reply_floats(fn)
  local ok, err = pcall(fn)
  for _, w in ipairs(reply_floats()) do pcall(vim.api.nvim_win_close, w, true) end
  vim.fn.setreg('"', '')
  if not ok then error(err, 0) end
end

local function set_reply_lines(lines)
  local _, buf = reply_float()
  assert.truthy(buf, 'reply float is current')
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end

-- A comment on line 5 with an agent reply, approved
local function approved_on_line_5()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'Will fix'), 'responded', 'respond')
  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'replied', 'approve')
  vim.fn.cursor(5, 1)
  return id
end

local REPLY_NOT_SAVED = 'review: the reply was not saved ('

assert.run_test(':ReviewReply types a reply in a float; it ends the approval', function()
  local id = approved_on_line_5()
  assert.equals(store.is_approved(store.get(id)), true, 'approved first')
  with_reply_floats(function()
    vim.cmd('ReviewReply')
    local win, buf = reply_float()
    assert.truthy(win, 'float is current')
    assert.truthy(named_for(buf, 'review://reply/', id), 'named for the comment')
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' Reply ', 'titled')

    local printed = capture_print(function() keys('<CR>') end)
    assert.equals(printed[1], 'Comment text is empty (q to cancel)', 'empty text is refused')
    assert.truthy(reply_float(), 'the float stays open')
    assert.equals(#store.turns(store.get(id)), 2, 'nothing written')

    set_reply_lines({ 'looks good' })
    printed = capture_print(function() keys('<CR>') end)
    assert.equals(printed[1], 'replied', 'says replied')
    assert.falsy(reply_float(), 'the float closed')
  end)
  local c = store.get(id)
  assert.equals(turn_list(c),
    'agent:reply:Will fix user:approve:nil user:reply:looks good', 'the turns')
  local lines = edit_mod.thread_lines(c, 80)
  assert.equals(lines[#lines], 'You: looks good', 'the turn line')
  assert.equals(store.is_approved(c), false, 'no longer approved')
  qf.clear_review()
end)

assert.run_test(':ReviewReply saved with :w keeps both lines in one turn', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local n = #replies()
  with_reply_floats(function()
    vim.cmd('ReviewReply')
    local win = reply_float()
    assert.truthy(win, 'float is current')
    set_reply_lines({ 'first line', 'second line' })
    local printed = capture_print(function() vim.cmd('write') end)
    assert.equals(printed[1], 'replied', 'says replied')
    vim.wait(100, function() return not vim.api.nvim_win_is_valid(win) end)
    assert.falsy(vim.api.nvim_win_is_valid(win), 'float closed')

    assert.equals(#replies(), n + 1, 'one reply event')
    assert.equals(turn_list(store.get(id)), 'user:reply:first line\nsecond line', 'one turn')
    vim.fn.cursor(5, 1)
    qf.view_comment()
    local shown = {}
    for _, w in ipairs(reply_floats()) do
      vim.list_extend(shown, vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false))
    end
    assert.truthy(vim.tbl_contains(shown, 'You: first line'), 'the view shows the first line')
    assert.truthy(vim.tbl_contains(shown, 'second line'), 'and the second')
  end)
  qf.clear_review()
end)

assert.run_test(':ReviewReply with text writes it and opens no float', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  with_reply_floats(function()
    local printed = capture_print(function() vim.cmd('ReviewReply looks good') end)
    assert.equals(printed[1], 'replied', 'says replied')
    assert.length(reply_floats(), 0, 'no float')
    assert.equals(vim.api.nvim_get_current_buf(), file_buf, 'still in the file')
  end)
  assert.equals(turn_list(store.get(id)), 'user:reply:looks good', 'the turn')
  qf.clear_review()
end)

assert.run_test(':ReviewReply with two comments asks which, and replies only to the chosen one', function()
  local ids = two_on_line_5()
  local pickers = {}
  local original = vim.ui.select
  with_reply_floats(function()
    -- Answers after the command returned, from another line
    local answer
    vim.ui.select = function(items, opts, on_choice)
      table.insert(pickers, { prompt = opts.prompt, rows = vim.tbl_map(opts.format_item, items) })
      answer = function() on_choice(items[2]) end
    end
    local ok, err = pcall(function()
      vim.cmd('ReviewReply')
      assert.length(pickers, 1, 'one picker')
      assert.equals(pickers[1].prompt, 'Reply to which comment?', 'the title')
      assert.length(reply_floats(), 0, 'no float yet')
      vim.fn.cursor(1, 1)
      answer()
    end)
    vim.ui.select = original
    if not ok then error(err, 0) end

    local win, buf = reply_float()
    assert.truthy(win, 'the float opened after the late answer')
    assert.truthy(named_for(buf, 'review://reply/', ids[2]), 'for the chosen comment')
    set_reply_lines({ 'about the note' })
    keys('<CR>')
  end)
  assert.equals(turn_list(store.get(ids[2])), 'user:reply:about the note', 'the chosen comment has the turn')
  assert.equals(turn_list(store.get(ids[1])), '', 'the other has none')

  -- A cancelled picker opens nothing and says nothing
  vim.fn.cursor(5, 1)
  local n = #replies()
  local calls
  local printed = capture_print(function()
    local original_select = vim.ui.select
    vim.ui.select = function(_, _, on_choice) on_choice(nil) end
    local ok, err = pcall(function()
      calls = capture_notify(function() vim.cmd('ReviewReply') end)
    end)
    vim.ui.select = original_select
    if not ok then error(err, 0) end
  end)
  assert.length(printed, 0, 'nothing printed')
  assert.length(calls, 0, 'nothing notified')
  assert.length(reply_floats(), 0, 'no float')
  assert.equals(#replies(), n, 'nothing written')
  qf.clear_review()
end)

assert.run_test(':ReviewReply: q keeps typed text and warns; q on an empty float is silent', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local n = #replies()
  with_reply_floats(function()
    vim.fn.setreg('"', '')
    vim.cmd('ReviewReply')
    set_reply_lines({ 'hi' })
    local calls = capture_notify(function() keys('q') end)
    assert.falsy(reply_float(), 'the float closed')
    assert.length(calls, 1, 'one message')
    assert.equals(calls[1].msg, REPLY_NOT_SAVED .. 'cancelled); the text is in register "', 'the warning')
    assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
    assert.equals(vim.fn.getreg('"'), 'hi', 'the text is in the register')
    assert.equals(#replies(), n, 'nothing written')

    vim.fn.cursor(5, 1)
    vim.cmd('ReviewReply')
    assert.truthy(reply_float(), 'float opened again')
    calls = capture_notify(function() keys('q') end)
    assert.length(calls, 0, 'an empty float closes silently')
  end)
  assert.equals(turn_list(store.get(id)), '', 'no turn')
  qf.clear_review()
end)

assert.run_test(':ReviewReply on a comment deleted meanwhile closes and keeps the text', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  with_reply_floats(function()
    vim.cmd('ReviewReply')
    set_reply_lines({ 'too late' })
    assert.equals(store.remove(id), 1, 'the comment is deleted')
    local n = #replies()
    local calls = capture_notify(function() keys('<CR>') end)
    assert.falsy(reply_float(), 'the float closed')
    assert.length(calls, 1, 'one message')
    assert.equals(calls[1].msg, REPLY_NOT_SAVED .. 'the comment no longer exists); the text is in register "',
      'the warning')
    assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
    assert.equals(#replies(), n, 'no reply event')
    assert.equals(vim.fn.getreg('"'), 'too late', 'the text is in the register')
  end)
  qf.clear_review()
end)

assert.run_test(':ReviewReply warns when the store refuses the reply', function()
  qf.clear_review()
  vim.fn.cursor(5, 1)
  qf.add_comment('ISSUE', nil, 'Test comment')
  local id = qf.comments()[1].id
  local original = store.reply
  store.reply = function() return nil, 'boom' end
  local ok, err = pcall(function()
    with_reply_floats(function()
      vim.cmd('ReviewReply')
      set_reply_lines({ 'try' })
      local calls = capture_notify(function() keys('<CR>') end)
      assert.truthy(reply_float(), 'the float stays open')
      assert.length(calls, 1, 'one message')
      assert.equals(calls[1].msg, REPLY_NOT_SAVED .. 'boom); the text is in register "', 'the warning')
      assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
      assert.equals(vim.fn.getreg('"'), 'try', 'the text is in the register')
    end)
    vim.fn.cursor(5, 1)
    with_reply_floats(function()
      local calls = capture_notify(function() vim.cmd('ReviewReply x') end)
      assert.length(reply_floats(), 0, 'no float')
      assert.length(calls, 1, 'one message')
      assert.equals(calls[1].msg, REPLY_NOT_SAVED .. 'boom); the text is in register "', 'the same warning')
      assert.equals(calls[1].level, vim.log.levels.WARN, 'at WARN')
    end)
  end)
  store.reply = original
  if not ok then error(err, 0) end
  assert.equals(turn_list(store.get(id)), '', 'no turn')
  qf.clear_review()
end)

local NOT_ADDED = 'review: ISSUE comment was not added (cancelled); the text is in register "'

-- add_comment('ISSUE') on `line`: the float opens, `text` is typed into it
-- (none: left empty) and `close` ('<CR>' to save, 'q' to close) is pressed;
-- returns the notifies and what was printed
local function float_add(line, text, close)
  local calls, printed
  vim.fn.cursor(line, 1)
  calls = capture_notify(function()
    printed = capture_print(function()
      qf.add_comment('ISSUE')
      local win, buf = new_float()
      assert.truthy(win, 'the float opened')
      if text then vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n', { plain = true })) end
      press(close)
    end)
  end)
  close_new_floats()
  return calls, printed
end

-- The lines the next float on `line` starts with (closed again, silently)
local function float_start(line)
  vim.fn.cursor(line, 1)
  qf.add_comment('ISSUE')
  local _, buf = new_float()
  assert.truthy(buf, 'the float opened')
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '' })
  press('q')
  return lines
end

assert.run_test('a new-comment float closed with text warns and keeps its text as a draft for those lines', function()
  qf.clear_review()
  vim.fn.setreg('"', '')
  local calls = float_add(4, 'hello', 'q')
  assert.length(qf.comments(), 0, 'no comment added')
  assert.equals(vim.fn.getreg('"'), 'hello', 'text in register "')
  assert.equals(#calls, 1, 'one notify')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'a warning')
  assert.equals(calls[1].msg, NOT_ADDED, 'says why')

  -- The next float on the line starts with the draft: <CR> adds it
  local printed
  calls, printed = float_add(4, nil, '<CR>')
  assert.equals(#calls, 0, 'no notify')
  assert.length(printed, 1, 'one message')
  assert.truthy(printed[1]:find('ISSUE added to ', 1, true), 'says added: ' .. printed[1])
  local list = qf.comments()
  assert.length(list, 1, 'draft added')
  assert.equals(list[1].body, 'hello', 'draft text')

  -- The add cleared the draft: the next float opens empty
  same(float_start(4), { '' }, 'empty again')
  qf.clear_review()
end)

assert.run_test('a new-comment float draft is kept per line', function()
  qf.clear_review()
  float_add(1, 'hello', 'q')
  same(float_start(2), { '' }, 'line 2 float opens empty')
  same(float_start(1), { 'hello' }, 'line 1 float starts with the draft')
  -- A draft emptied by hand is gone
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  local _, buf = new_float()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '' })
  press('q')
  same(float_start(1), { '' }, 'an emptied draft is not offered again')
  assert.length(qf.comments(), 0, 'nothing added')
  qf.clear_review()
end)

assert.run_test('an empty new-comment float stays open on <CR> and says so; closing it is silent', function()
  qf.clear_review()
  local ok, err = pcall(function()
    vim.fn.cursor(6, 1)
    local calls = capture_notify(function()
      local printed = capture_print(function()
        qf.add_comment('ISSUE')
        assert.truthy(new_float(), 'the float opened')
        press('<CR>')
      end)
      assert.length(printed, 1, 'one message')
      assert.equals(printed[1], 'Comment text is empty (q to cancel)', 'the message')
      assert.truthy(new_float(), 'the float stays open')
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { '  ', '' })
      printed = capture_print(function() press('<CR>') end)
      assert.equals(printed[1], 'Comment text is empty (q to cancel)', 'blank text too')
      press('q')
    end)
    assert.equals(#calls, 0, 'no notify on an empty close')
    assert.length(qf.comments(), 0, 'nothing added')
  end)
  close_new_floats()
  if not ok then error(err, 0) end
end)

assert.run_test('the new-comment float is titled with its type and range, and a cycle key changes the type', function()
  qf.clear_review()
  local cycle_before = edit_mod.current_cycle_type()
  local types = utils.get_comment_types()
  local ok, err = pcall(function()
    vim.fn.cursor(3, 1)
    qf.add_comment('ISSUE')
    local win, buf = new_float()
    assert.equals(vim.api.nvim_buf_get_name(buf):match('^review://new/'), 'review://new/', 'named as a new comment')
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ISSUE comment ', 'titled')
    press('q')

    qf.add_comment('ISSUE', { 3, 7 })
    win = new_float()
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1], ' ISSUE comment (L3-7) ', 'a range is in the title')
    press('+')
    assert.equals(vim.api.nvim_win_get_config(win).title[1][1],
      ' ' .. types[2]:upper() .. ' comment (L3-7) ', 'a cycle key retitles')
    test_helper.type_comment('line one\nline two')
  end)
  close_new_floats()
  if not ok then error(err, 0) end
  local list = qf.comments()
  assert.length(list, 1, 'one comment')
  assert.equals(list[1].kind, types[2], 'saved with the next type')
  assert.equals(list[1].body, 'line one\nline two', 'a two-line body')
  assert.equals(list[1].lnum, 3, 'start line')
  assert.equals(list[1].end_lnum, 7, 'end line')
  assert.equals(edit_mod.current_cycle_type(), cycle_before, 'the add cycle is untouched')
  qf.clear_review()
end)

local compose = require('review.compose')

assert.run_test('compose.submit closes after a save and keeps the text after a refusal', function()
  local function target(...)
    local ret = { ... }
    return {
      subject = 'the reply', verb = 'saved',
      write = function() return unpack(ret, 1, 2) end,
    }
  end
  local printed, warned = {}, {}
  local real_print, real_notify = _G.print, vim.notify
  _G.print = function(m) table.insert(printed, m) end
  vim.notify = function(m) table.insert(warned, m) end
  local ok, results = pcall(function()
    local r = {}
    r.saved = compose.submit(target('saved', 'Reply saved'), 'text')
    r.unchanged = compose.submit(target('unchanged'), 'text')
    r.boom = compose.submit(target(nil, 'boom'), 'kept text')
    local boom_reg = vim.fn.getreg('"')
    r.gone = compose.submit(target('gone', 'ignored'), 'gone text')
    r.gone_reg = vim.fn.getreg('"')
    r.bare = compose.submit(target(nil), 'bare text')
    r.boom_reg = boom_reg
    return r
  end)
  _G.print, vim.notify = real_print, real_notify
  assert.truthy(ok, tostring(results))
  assert.equals(results.saved, true, 'a save may close')
  same(printed, { 'Reply saved' }, 'only the save prints')
  assert.equals(results.unchanged, true, 'unchanged may close')
  assert.equals(results.boom, false, 'a refusal keeps the float')
  assert.equals(results.boom_reg, 'kept text', 'the text is in register "')
  assert.equals(results.bare, false, 'a refusal without a reason keeps the float')
  assert.equals(warned[1], 'review: the reply was not saved (boom); the text is in register "', 'reason warned')
  assert.equals(warned[2], 'review: the reply was not saved (the comment no longer exists); the text is in register "',
    'gone warned')
  assert.equals(results.gone, true, 'a gone comment may close')
  assert.equals(results.gone_reg, 'gone text', 'the gone text is in register "')
  assert.equals(warned[3], 'review: the reply was not saved (the review could not be changed); the text is in register "',
    'fallback reason')
  assert.equals(vim.fn.getreg('"'), 'bare text', 'the last refusal is in register "')
end)

assert.run_test('fingerprint: thread and code count; ids, times, anchors and line numbers do not', function()
  qf.clear_review()
  vim.api.nvim_set_current_buf(file_buf)
  qf.add_comment('ISSUE', { 3, 4 }, 'Test comment')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'Will fix'), 'responded', 'respond')
  local c = store.get(id)
  local fp = store.fingerprint(c)
  assert.truthy(fp:match('^%x+$') and #fp == 64, 'sha256 hex')
  assert.equals(store.fingerprint(vim.deepcopy(c)), fp, 'a copy')
  assert.equals(store.fingerprint(store.get(id)), fp, 'read again')

  -- Lines inserted above move the comment, not its fingerprint
  local lnum = c.anchor.lnum
  vim.api.nvim_buf_set_lines(file_buf, 0, 0, false, { 'new a', 'new b' })
  local moved = store.get(id)
  assert.equals(store.pos(moved).lnum, lnum + 2, 'the comment moved')
  assert.equals(store.fingerprint(moved), fp, 'moved by inserted lines')
  vim.api.nvim_buf_set_lines(file_buf, 0, 2, false, {})
  assert.equals(store.fingerprint(store.get(id)), fp, 'and back')

  -- A change of a commented line changes it; of another line does not
  local before = vim.api.nvim_buf_get_lines(file_buf, 0, -1, false)
  vim.api.nvim_buf_set_lines(file_buf, 0, 1, false, { 'other' })
  assert.equals(store.fingerprint(store.get(id)), fp, 'a line outside the comment')
  vim.api.nvim_buf_set_lines(file_buf, 0, -1, false, before)
  vim.api.nvim_buf_set_lines(file_buf, 3, 4, false, { 'line 4 edited' })
  local edited = store.fingerprint(store.get(id))
  assert.truthy(edited ~= fp, 'a commented line changed')
  vim.api.nvim_buf_set_lines(file_buf, 0, -1, false, before)
  assert.equals(store.fingerprint(store.get(id)), fp, 'restored')

  -- Thread and type: each field counts
  local record = require('review.store.record')
  local code = { 'a' }
  local base = { kind = 'issue', body = 'b', replies = { { author = 'agent', kind = 'reply', text = 'x', eid = 'e1', ts = 1 } } }
  local bfp = record.fingerprint(base, code)
  local function with(change)
    local copy = vim.deepcopy(base)
    change(copy)
    return record.fingerprint(copy, code)
  end
  assert.equals(with(function(x) x.replies[1].eid, x.replies[1].ts = 'e2', 9 end), bfp, 'eid and ts are not in it')
  assert.truthy(with(function(x) x.kind = 'note' end) ~= bfp, 'type')
  assert.truthy(with(function(x) x.body = 'c' end) ~= bfp, 'text')
  assert.truthy(with(function(x) x.replies[1].author = 'user' end) ~= bfp, 'turn author')
  assert.truthy(with(function(x) x.replies[1].kind = 'approve' end) ~= bfp, 'turn kind')
  assert.truthy(with(function(x) x.replies[1].text = 'y' end) ~= bfp, 'turn text')
  assert.truthy(with(function(x) x.replies[1].text = nil end) ~= bfp, 'turn text removed')
  assert.truthy(with(function(x) table.insert(x.replies, { author = 'user', kind = 'approve' }) end) ~= bfp, 'a turn')
  assert.truthy(record.fingerprint(base, { 'b' }) ~= bfp, 'code')
  local legacy = { kind = 'issue', body = 'b', response = 'x' }
  assert.equals(record.fingerprint(legacy, code), bfp, 'a legacy response equals a replies turn')
  vim.bo[file_buf].modified = false
  qf.clear_review()
end)

test_helper.cleanup_test_environment()

return assert
