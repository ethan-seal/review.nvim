-- Tests for the review comment picker (:ReviewList, keymaps.open_list) and
-- its delete and edit keys
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning review picker tests...')

local qf = test_helper.setup_test_environment()
test_helper.create_test_file('line 1\nline 2\nline 3\nline 4\n')
local with_telescope = test_helper.with_telescope
local log = require('review.log')

-- Comments on the given lines (default 1 and 3), with the file window current
local function add_comments(lines)
  qf.clear_review()
  vim.cmd('only')
  for i, lnum in ipairs(lines or { 1, 3 }) do
    vim.fn.cursor(lnum, 1)
    qf.add_comment(i % 2 == 1 and 'NOTE' or 'ISSUE', nil, 'Test comment')
  end
end

local function ids()
  return vim.tbl_map(function(c) return c.id end, qf.comments())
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

-- As another Neovim would: delete the comment and restore it, which moves
-- it to the end of the review
local function other_moves_to_end(id)
  local c
  for _, x in ipairs(test_helper.saved(test_helper.segment_path(1))) do
    if x.id == id then c = x end
  end
  assert.truthy(log.append(test_helper.segment_path(1), {
    log.event('delete', { id = id, comment = c }),
    log.event('restore', { id = id, comment = c }),
  }), 'appended')
end

local function other_deletes(id)
  local c
  for _, x in ipairs(test_helper.saved(test_helper.segment_path(1))) do
    if x.id == id then c = x end
  end
  assert.truthy(log.append(test_helper.segment_path(1), {
    log.event('delete', { id = id, comment = c }),
  }), 'appended')
end

-- Close every editor float a test opened (one left open would take over
-- every later test)
local function close_editors()
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    if name:match('^review://edit/') then pcall(vim.api.nvim_win_close, win, true) end
  end
end

-- Run body with the delete, edit and list keys enabled, then restore the
-- test configuration
local function with_keys(keymaps, body)
  local ok, err = pcall(function()
    qf.setup({ storage_file = test_helper.storage_file, keymaps = keymaps })
    body()
  end)
  close_editors()
  test_helper.setup_test_environment()
  if not ok then error(err, 0) end
end
local KEYS = { open_list = '<leader>co', delete_comment = '<leader>cd', edit = '<leader>cm' }

assert.run_test('picker rows carry the comment id; export keeps the context', function()
  add_comments()
  local comments = qf.comments()
  with_telescope(function(state)
    qf.pick()
    local p = state.picker
    assert.length(p.results, 2, 'two rows')
    for i = 1, 2 do
      assert.truthy(comments[i].id, 'comment has an id')
      assert.equals(p.results[i].value.id, comments[i].id, 'row ' .. i .. ' carries the id')
      assert.equals(type(comments[i].context), 'table', 'stored context kept')
      assert.equals(comments[i].context.id, nil, 'id not written into the stored context')
    end
  end)
  local config = require('review.config')
  local md = require('review.export').to_markdown(comments, config.options)
  assert.truthy(md and md:find('   ```', 1, true), 'export still emits the snippet')
  qf.clear_review()
end)

assert.run_test('a picker row shows only the first line of a multiline body and response', function()
  qf.clear_review()
  local store = require('review.store')
  local file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p')
  store.add({ filename = file, lnum = 2, kind = 'note', body = 'first\nsecond', response = 'r1\nr2' })
  local text = test_helper.picker_rows()[1].text
  assert.truthy(vim.startswith(text, '[NOTE] first | Response: '), 'row text: ' .. text)
  assert.falsy(text:find('second', 1, true), 'second body line not in the row: ' .. text)
  assert.falsy(text:find('\n', 1, true), 'no newline in the row: ' .. text)
  assert.falsy(text:find('r2', 1, true), 'second response line not in the row: ' .. text)
  qf.clear_review()
end)

assert.run_test('the prompt matches later body lines and every turn, not only the row', function()
  qf.clear_review()
  local store = require('review.store')
  local file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p')
  store.add({ filename = file, lnum = 2, kind = 'note', body = 'first\nhidden body line' })
  store.add({ filename = file, lnum = 3, kind = 'note', body = 'other' })
  local id = ids()[1]
  assert.equals(store.respond(id, 'older answer'), 'responded', 'answered')
  assert.equals(store.reply(id, 'user', 'reply', 'my follow-up'), 'replied', 'followed up')
  assert.equals(store.respond(id, 'newest answer'), 'responded', 'answered again')
  with_telescope(function(state)
    qf.pick()
    local p = state.picker
    assert.falsy(p.results[1].display:find('older', 1, true), 'older answer not in the row')
    for _, prompt in ipairs({ 'hidden body line', 'older answer', 'my follow-up', 'newest answer' }) do
      p:type(prompt)
      assert.truthy(vim.deep_equal(p:ids(), { id }), prompt .. ' finds the comment: ' .. vim.inspect(p:ids()))
    end
  end)
  qf.clear_review()
end)

assert.run_test('each prompt word matches as typed, in any order, ignoring case unless it has a capital', function()
  qf.clear_review()
  local store = require('review.store')
  local file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p')
  store.add({ filename = file, lnum = 1, kind = 'note', body = 'Rename the parser' })
  store.add({ filename = file, lnum = 2, kind = 'note', body = 'rename later' })
  store.add({ filename = file, lnum = 3, kind = 'note', body = 'random name' })
  local cap, low, other = unpack(ids())
  with_telescope(function(state)
    qf.pick()
    local p = state.picker
    local function shows(prompt, want)
      p:type(prompt)
      assert.truthy(vim.deep_equal(p:ids(), want), prompt .. ': ' .. vim.inspect(p:ids()))
    end
    shows('rnm', {})
    shows('rename', { cap, low })
    shows('Rename', { cap })
    shows('parser rename', { cap })
    shows('name', { cap, low, other })
    local hl = p.spec.sorter:highlighter('type:note name ren', '[NOTE] Rename renamed')
    assert.truthy(vim.deep_equal(hl, { { start = 10, finish = 13 }, { start = 17, finish = 20 },
      { start = 8, finish = 10 }, { start = 15, finish = 17 } }), 'every occurrence of each word, not the filter: '
      .. vim.inspect(hl))
  end)
  qf.clear_review()
end)

assert.run_test('the previews mark the prompt words in the thread, not in the path or the code', function()
  qf.clear_review()
  local path = vim.fn.tempname() .. '-rename.txt'
  vim.fn.writefile({ 'rename here', 'b' }, path)
  local ok, err = pcall(function()
    local store = require('review.store')
    store.add({ filename = path, lnum = 1, kind = 'note', body = 'Rename it\nthen rename back' })
    store.respond(ids()[1], 'renamed')
    with_telescope(function(state)
      qf.pick()
      local p = state.picker
      p:type('type:note ren')
      for _, index in ipairs({ 1, 3 }) do
        local lines, marks = p:preview(index, 60)
        local marked = vim.tbl_map(function(m) return { lines[m[1] + 1], lines[m[1] + 1]:sub(m[2] + 1, m[3]) } end, marks)
        assert.truthy(vim.deep_equal(marked, {
          { '[NOTE] Rename it', 'Ren' }, { 'then rename back', 'ren' }, { 'Agent: renamed', 'ren' },
        }), 'preview ' .. index .. ' marks: ' .. vim.inspect(marked))
      end
      p:type('')
      local _, marks = p:preview(1, 60)
      assert.length(marks, 0, 'no marks for an empty prompt')
    end)
  end)
  os.remove(path)
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('type:, is: and file: words filter the rows, case-insensitively, with the rest as text', function()
  qf.clear_review()
  local store = require('review.store')
  local file = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p')
  local other = vim.fn.tempname() .. '-Other.lua'
  vim.fn.writefile({ 'x', 'y' }, other)
  local ok, err = pcall(function()
    store.add({ filename = file, lnum = 1, kind = 'note', body = 'rename http://x' })
    store.add({ filename = file, lnum = 2, kind = 'issue', body = 'rename too' })
    store.add({ filename = other, lnum = 1, kind = 'issue', body = 'unrelated' })
    local note, issue, away = unpack(ids())
    assert.equals(store.respond(note, 'done'), 'responded', 'answered')
    assert.equals(store.set_approve(note, true, store.fingerprint(store.get(note))), 'replied', 'approved')
    with_telescope(function(state)
      qf.pick()
      local p = state.picker
      local function shows(prompt, want)
        p:type(prompt)
        assert.truthy(vim.deep_equal(p:ids(), want), prompt .. ': ' .. vim.inspect(p:ids()))
      end
      shows('type:iss', { issue, away })
      shows('Type:ISSUE', { issue, away })
      shows('type:', { note, issue, away })
      shows('is:approved', { note })
      shows('is:open', { issue, away })
      shows('is:o', { issue, away })
      shows('file:other.LUA', { away })
      shows('type:issue file:test_file', { issue })
      shows('rename type:issue', { issue })
      shows('type:issue rename', { issue })
      shows('rename type:bug', {})
      -- Not a filter key: the word stays text
      shows('http://x', { note })
    end)
  end)
  os.remove(other)
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('the preview shows the whole wrapped thread, then the numbered code around the comment', function()
  qf.clear_review()
  local path = vim.fn.tempname() .. '-preview.txt'
  local file_lines = {}
  for i = 1, 20 do file_lines[i] = 'line ' .. i end
  vim.fn.writefile(file_lines, path)
  local ok, err = pcall(function()
    local store = require('review.store')
    local long = string.rep('word ', 20)
    store.add({ filename = path, lnum = 8, end_lnum = 9, kind = 'issue', body = 'first\n' .. long,
      response = 'r1\nr2' })
    with_telescope(function(state)
      qf.pick()
      local both = state.picker:preview(1, 40)
      assert.equals(both[1], vim.fn.fnamemodify(path, ':.') .. ':8-9', 'location header')
      local sep
      for i, l in ipairs(both) do
        if not sep and l:find('─', 1, true) then sep = i end
      end
      assert.truthy(sep, 'separator: ' .. vim.inspect(both))
      -- The location is a path, left whole; the thread follows it
      local thread = vim.list_slice(both, 2, sep - 1)
      for _, want in ipairs({ '[ISSUE:L8-9] first', 'Agent: r1', 'r2' }) do
        assert.contains(thread, want, 'thread line ' .. want)
      end
      for _, l in ipairs(thread) do
        assert.truthy(vim.fn.strdisplaywidth(l) <= 40, 'wrapped to the window: ' .. l)
      end
      assert.truthy(#vim.tbl_filter(function(l) return l:find('word') end, thread) > 1, 'long body wrapped')
      local code = vim.list_slice(both, sep + 1)
      local want = {}
      for n = 3, 14 do table.insert(want, string.format('%2d  line %d', n, n)) end
      assert.equals(table.concat(code, '\n'), table.concat(want, '\n'), 'five lines either side')

      local thread_only = state.picker:preview(3, 40)
      assert.contains(thread_only, 'r2', 'thread view has the reply')
      assert.falsy(vim.iter(thread_only):find(function(l) return l:find('line 8', 1, true) end),
        'thread view has no code: ' .. vim.inspect(thread_only))
    end)
  end)
  os.remove(path)
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('Enter opens a shifted comment with its preview', function()
  local path = vim.fn.tempname() .. '-picked.txt'
  vim.fn.writefile({ 'a', 'b', 'c', 'd', 'e' }, path)
  local function floats()
    return vim.tbl_filter(function(w) return vim.api.nvim_win_get_config(w).relative ~= '' end,
      vim.api.nvim_list_wins())
  end
  local ok, err = pcall(function()
    qf.clear_review()
    vim.cmd('only')
    local home = vim.api.nvim_get_current_buf()
    vim.cmd('edit ' .. vim.fn.fnameescape(path))
    local buf = vim.api.nvim_get_current_buf()
    vim.fn.cursor(3, 1)
    qf.add_comment('ISSUE', nil, 'Test comment')
    vim.api.nvim_set_current_buf(home)
    vim.cmd('bwipeout! ' .. buf)
    vim.fn.writefile({ 'x', 'y', 'a', 'b', 'c', 'd', 'e' }, path)
    with_telescope(function(state)
      qf.pick()
      assert.length(state.picker.results, 1, 'one row')
      assert.equals(state.picker.results[1].display, '[ISSUE] Test comment', 'row text')
      state.picker.on_enter()
    end)
    vim.wait(100, function() return #floats() > 0 end)
    assert.equals(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p'),
      vim.fn.fnamemodify(path, ':p'), 'in the picked file')
    assert.equals(vim.fn.line('.'), 5, 'on the shifted line')
    assert.length(floats(), 1, 'preview open')
  end)
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  pcall(vim.cmd, 'bwipeout! ' .. vim.fn.fnameescape(path))
  os.remove(path)
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('an approved comment is marked in the picker row and the markdown line reference', function()
  add_comments()
  local store = require('review.store')
  local config = require('review.config')
  local export = require('review.export')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'renamed it'), 'responded', 'answered')

  -- The picker rows and the markdown item of the comment on line 1
  local function shown()
    local rows
    with_telescope(function(state)
      qf.pick()
      rows = vim.tbl_map(function(e) return e.display end, state.picker.results)
    end)
    local md = export.to_markdown(qf.comments(), config.options)
    return rows[1], md:match('[^\n]*test_file%.txt:1[^\n]*'), rows[2]
  end

  local row, item = shown()
  assert.truthy(vim.startswith(row, '[NOTE] '), 'no mark before approval: ' .. row)
  assert.falsy(item:find('(approved)', 1, true), 'no mark before approval: ' .. item)

  assert.equals(store.set_approve(id, true, store.fingerprint(store.get(id))), 'replied', 'approved')
  local other
  row, item, other = shown()
  assert.truthy(vim.startswith(row, '[approved] [NOTE] '), 'row starts [approved]: ' .. row)
  assert.truthy(row:find(' | Response: renamed it', 1, true), 'the response stays: ' .. row)
  assert.truthy(item:find('test_file.txt:1 (approved)`', 1, true), 'line reference ends (approved): ' .. item)
  assert.truthy(vim.startswith(other, '[ISSUE] '), 'the other comment has no mark: ' .. other)

  assert.equals(store.set_approve(id, false), 'replied', 'approval withdrawn')
  row, item = shown()
  assert.truthy(vim.startswith(row, '[NOTE] '), 'no mark after it is withdrawn: ' .. row)
  assert.falsy(item:find('(approved)', 1, true), 'no mark after it is withdrawn: ' .. item)
  qf.clear_review()
end)

assert.run_test('opened in the preview, a comment stays approvable across a reload and a save, not across a change', function()
  add_comments()
  local store = require('review.store')
  local id = ids()[1]
  assert.equals(store.respond(id, 'renamed it'), 'responded', 'answered')
  vim.fn.cursor(1, 1)
  local function approve()
    local _, notified = capture(function() vim.cmd('ReviewApprove') end)
    assert.length(notified, 1, 'one message')
    return notified[1].msg
  end
  with_telescope(function(state)
    qf.pick()
    state.picker:preview(1, 60)
  end)
  assert.equals(store.reload(), true, 'reloaded')
  vim.cmd('write')
  assert.equals(approve(), 'approved', 'approved after the reload and the save')

  assert.equals(approve(), 'unapproved', 'withdrawn')
  with_telescope(function(state)
    qf.pick()
    state.picker:preview(1, 60)
  end)
  assert.equals(store.respond(id, 'and another thing'), 'responded', 'the agent replies after the preview')
  assert.equals(approve(), 'review: the comment changed since you opened it; open it again to approve',
    'refused after the thread changed')
  assert.equals(store.is_approved(store.get(id)), false, 'not approved')
  qf.clear_review()
end)

assert.run_test('dd with an unreadable storage file says so and deletes nothing', function()
  add_comments()
  local ok, err = pcall(with_telescope, function(state)
    qf.pick()
    local p = state.picker
    local log_path = test_helper.segment_path(1)
    vim.fn.writefile({ 'not json' }, log_path)

    local printed, calls = capture(function() p:press('dd') end)
    local warned = false
    for _, c in ipairs(calls) do
      if c.level == vim.log.levels.WARN and c.msg:find('the comment was not deleted', 1, true) then warned = true end
    end
    assert.truthy(warned, 'warns that the comment was not deleted')
    for _, line in ipairs(printed) do
      assert.falsy(line:find('no longer exists', 1, true), 'does not claim the comment is gone')
    end
    assert.equals(vim.fn.readfile(log_path)[1], 'not json', 'log untouched')
    assert.length(vim.fn.readfile(log_path), 1, 'nothing appended')
    assert.truthy(p:is_open(), 'picker still open')
  end)
  test_helper.remove_storage()
  qf.clear_review()
  if not ok then error(err, 0) end
end)

assert.run_test('<leader>co and :ReviewList open the review picker', function()
  with_keys(KEYS, function()
    add_comments()
    with_telescope(function(state)
      vim.fn.maparg('<leader>co', 'n', false, true).callback()
      assert.equals(state.made, 1, '<leader>co made a picker')
      assert.equals(state.picker.spec.prompt_title, 'Review comments', 'the review picker')
      assert.truthy(vim.deep_equal(state.picker:ids(), ids()), 'listing the review')
      vim.api.nvim_buf_delete(state.picker.bufnr, { force = true })
      vim.cmd('ReviewList')
      assert.equals(state.made, 2, ':ReviewList made a picker')
      assert.equals(state.picker.spec.prompt_title, 'Review comments', 'the review picker')
    end)
  end)
  qf.clear_review()
end)

assert.run_test('<leader>co and :ReviewList without Telescope warn once and open no window', function()
  with_keys(KEYS, function()
    add_comments()
    for _, open in ipairs({
      function() vim.fn.maparg('<leader>co', 'n', false, true).callback() end,
      function() vim.cmd('ReviewList') end,
    }) do
      local wins = #vim.api.nvim_list_wins()
      package.loaded.telescope = nil
      package.preload.telescope = function() error('not installed') end
      local ok, _, notified = pcall(capture, open)
      package.preload.telescope = nil
      assert.truthy(ok, 'no error: ' .. tostring(_))
      assert.length(notified, 1, 'one warning: ' .. vim.inspect(notified))
      assert.equals(notified[1].msg, 'review: Telescope is not installed', 'the warning')
      assert.equals(notified[1].level, vim.log.levels.WARN, 'at WARN')
      assert.equals(#vim.api.nvim_list_wins(), wins, 'no window opened')
    end
  end)
  qf.clear_review()
end)

assert.run_test('delete keeps the picker open on the next row and deletes the selected id after a reorder', function()
  with_keys(KEYS, function()
    add_comments({ 1, 2, 3 })
    local c1, c2, c3 = unpack(ids())
    with_telescope(function(state)
      qf.pick()
      local p = state.picker
      p:type('Test')
      p:select(c2)
      p:press('<leader>cd')
      assert.truthy(vim.deep_equal(ids(), { c1, c3 }), 'the selected comment deleted')
      assert.truthy(p:is_open(), 'picker still open')
      assert.equals(p.prompt, 'Test', 'prompt kept')
      assert.truthy(vim.deep_equal(p:ids(), { c1, c3 }), 'its row gone')
      assert.equals(p:selected_id(), c3, 'the next row selected')

      p:select(c3)
      p:press('dd')
      assert.truthy(vim.deep_equal(ids(), { c1 }), 'the last row deleted')
      assert.equals(p:selected_id(), c1, 'the nearest remaining row selected')
    end)

    add_comments()
    local d1, d3 = unpack(ids())
    with_telescope(function(state)
      qf.pick()
      local p = state.picker
      p:select(d1)
      other_moves_to_end(d1)
      p:press('dd')
      assert.truthy(vim.deep_equal(ids(), { d3 }), 'the selected comment deleted, not the one now first')
    end)
  end)
  qf.clear_review()
end)

assert.run_test('edit closes the picker and edits the selected id after a reorder', function()
  with_keys(KEYS, function()
    add_comments()
    local c1 = ids()[1]
    with_telescope(function(state)
      qf.pick()
      local p = state.picker
      p:select(c1)
      other_moves_to_end(c1)
      p:press('<leader>cm')
      assert.falsy(p:is_open(), 'picker closed')
      assert.truthy(vim.api.nvim_buf_get_name(0):match('^' .. vim.pesc('review://edit/' .. c1) .. '@%x+$'), 'editor for the selected comment')
    end)
  end)
  qf.clear_review()
end)

assert.run_test('edit and delete on a comment another Neovim removed say so', function()
  with_keys(KEYS, function()
    for _, key in ipairs({ '<leader>cm', 'dd' }) do
      add_comments()
      local c1, c3 = unpack(ids())
      with_telescope(function(state)
        qf.pick()
        local p = state.picker
        p:select(c1)
        other_deletes(c1)
        local printed = capture(function() p:press(key) end)
        assert.truthy(vim.tbl_contains(printed, 'Comment no longer exists'), key .. ' says so: ' .. vim.inspect(printed))
        assert.truthy(vim.deep_equal(ids(), { c3 }), key .. ': the other comment kept')
        assert.equals(p:is_open(), key == 'dd', key .. ': picker open only after delete')
      end)
    end
  end)
  qf.clear_review()
end)

assert.run_test('with both action keys disabled dd still deletes and no custom key is mapped', function()
  -- The test configuration disables delete_comment and edit
  add_comments()
  local c1, c3 = unpack(ids())
  with_telescope(function(state)
    qf.pick()
    local p = state.picker
    assert.falsy(p:has_map('<leader>cd'), 'no delete key')
    assert.falsy(p:has_map('<leader>cm'), 'no edit key')
    assert.equals(vim.tbl_count(p.maps), 1, 'only dd mapped')
    p:select(c1)
    p:press('dd')
    assert.truthy(vim.deep_equal(ids(), { c3 }), 'dd deleted')
  end)
  qf.clear_review()
end)

test_helper.cleanup_test_environment()

return assert
