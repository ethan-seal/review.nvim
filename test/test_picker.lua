-- Tests for the review comment picker: row ids, approval marks and deleting
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning review picker tests...')

local qf = test_helper.setup_test_environment()
test_helper.create_test_file('line 1\nline 2\nline 3\nline 4\n')

-- Two comments, on lines 1 and 3, with the file window current
local function add_two_comments()
  qf.clear_review()
  vim.cmd('only')
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE')
end

local function close_lists()
  pcall(vim.cmd, 'lclose')
  pcall(vim.cmd, 'cclose')
  vim.cmd('only')
end

assert.run_test('review rows carry the comment id; export keeps the context', function()
  add_two_comments()
  qf.show_list()
  local rows, comments = vim.fn.getqflist(), qf.comments()
  assert.length(rows, 2, 'two rows')
  for i = 1, 2 do
    assert.truthy(comments[i].id, 'comment has an id')
    assert.equals(rows[i].user_data.id, comments[i].id, 'row ' .. i .. ' carries the id')
    assert.equals(type(comments[i].context), 'table', 'stored context kept')
    assert.equals(comments[i].context.id, nil, 'id not written into the stored context')
  end
  local config = require('quickfix-review.config')
  local md = require('quickfix-review.export').to_markdown(comments, config.options)
  assert.truthy(md and md:find('   ```', 1, true), 'export still emits the snippet')
  close_lists()
end)

assert.run_test('an approved comment is marked in the quickfix row and the markdown line reference', function()
  add_two_comments()
  local store = require('quickfix-review.store')
  local config = require('quickfix-review.config')
  local export = require('quickfix-review.export')
  local id = qf.comments()[1].id
  assert.equals(store.respond(id, 'renamed it'), 'responded', 'answered')

  -- The row and the markdown item of the comment on line 1
  local function shown()
    qf.show_list()
    local row = vim.fn.getqflist()[1].text
    close_lists()
    local md = export.to_markdown(qf.comments(), config.options)
    return row, md:match('[^\n]*test_file%.txt:1[^\n]*')
  end

  local row, item = shown()
  assert.truthy(vim.startswith(row, '[NOTE] '), 'no mark before approval: ' .. row)
  assert.falsy(item:find('(approved)', 1, true), 'no mark before approval: ' .. item)

  assert.equals(store.set_approve(id, true), 'replied', 'approved')
  row, item = shown()
  assert.truthy(vim.startswith(row, '[approved] [NOTE] '), 'row starts [approved]: ' .. row)
  assert.truthy(row:find(' | Response: renamed it', 1, true), 'the response stays: ' .. row)
  assert.truthy(item:find('test_file.txt:1 (approved)`', 1, true), 'line reference ends (approved): ' .. item)
  qf.show_list()
  local other = vim.fn.getqflist()[2].text
  close_lists()
  assert.truthy(vim.startswith(other, '[ISSUE] '), 'the other comment has no mark: ' .. other)

  assert.equals(store.set_approve(id, false), 'replied', 'approval withdrawn')
  row, item = shown()
  assert.truthy(vim.startswith(row, '[NOTE] '), 'no mark after it is withdrawn: ' .. row)
  assert.falsy(item:find('(approved)', 1, true), 'no mark after it is withdrawn: ' .. item)
  qf.clear_review()
end)

assert.run_test('dd with an unreadable storage file says so and deletes nothing', function()
  add_two_comments()
  qf.open_list()
  vim.fn.cursor(1, 1)
  local log_path = test_helper.segment_path(1)
  vim.fn.writefile({ 'not json' }, log_path)

  local calls = {}
  local original_notify, original_print = vim.notify, print
  vim.notify = function(msg, level) table.insert(calls, { msg = msg, level = level }) end
  local printed = {}
  print = function(...) table.insert(printed, table.concat({ ... }, ' ')) end
  local ok, err = pcall(qf.delete_comment_from_qf)
  vim.notify, print = original_notify, original_print
  assert.truthy(ok, 'no error: ' .. tostring(err))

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

  test_helper.remove_storage()
  close_lists()
end)

test_helper.cleanup_test_environment()

return assert
