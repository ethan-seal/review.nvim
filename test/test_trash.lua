-- Tests for the review trash (:ReviewTrash)
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning review trash tests...')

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

-- The floating windows open now
local function floats()
  local found = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then table.insert(found, win) end
  end
  return found
end

-- Run a quickfix navigation command the way the main loop would: the
-- command, then its CursorMoved (headless Neovim never fires it), then let
-- scheduled callbacks run
local function navigate(cmd)
  vim.cmd(cmd)
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  vim.wait(100, function() return #floats() > 0 end)
end

-- Close any float and leave no list behind for later tests
local function reset_nav()
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  close_lists()
  vim.fn.setqflist({})
end

assert.run_test(':ReviewTrash lists deleted comments, newest first, in a list of its own', function()
  add_two_comments()
  qf.show_list()
  local review_title = vim.fn.getqflist({ title = 0 }).title
  local ids = {}
  for i, c in ipairs(qf.comments()) do ids[i] = c.id end
  qf.delete_comment({ 1, 1 })
  qf.delete_comment({ 3, 3 })
  local live = vim.deepcopy(qf.comments())

  qf.show_trash()
  local list = vim.fn.getqflist({ title = 0, items = 0 })
  assert.equals(list.title, 'Review trash', 'titled')
  assert.truthy(list.title ~= review_title, 'not the review title')
  assert.equals(list.items[1].user_data.id, ids[2], 'newest deletion first')
  assert.equals(list.items[2].user_data.id, ids[1], 'then the older one')
  assert.equals(list.items[1].lnum, 3, 'at its line')
  assert.truthy(list.items[1].text:find('ISSUE', 1, true) and list.items[1].text:find(ids[2], 1, true),
    'kind and id shown: ' .. list.items[1].text)
  assert.truthy(vim.deep_equal(qf.comments(), live), 'the review is unchanged')

  -- A change to the review refreshes its own list, not the trash list
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local after = vim.fn.getqflist({ title = 0, items = 0 })
  assert.equals(after.title, 'Review trash', 'trash list still current')
  assert.length(after.items, #list.items, 'trash list not overwritten')
  close_lists()
  qf.clear_review()
end)

assert.run_test(':ReviewTrash shows ? for a removal whose ts is not a number', function()
  add_two_comments()
  local id = qf.comments()[1].id
  local fh = io.open(test_helper.segment_path(1), 'ab')
  fh:write(vim.json.encode({ op = 'delete', id = id, eid = 'foreign-1', ts = 'x' }) .. '\n')
  fh:close()
  local ok, err = pcall(qf.show_trash)
  assert.truthy(ok, 'no error: ' .. tostring(err))
  local list = vim.fn.getqflist({ title = 0, items = 0 })
  assert.equals(list.title, 'Review trash', 'trash listed')
  assert.equals(list.items[1].user_data.id, id, 'the deleted comment')
  assert.truthy(list.items[1].text:find('^%? delete'), 'time shown as ?: ' .. list.items[1].text)
  close_lists()
  qf.clear_review()
end)

assert.run_test('navigating Review trash opens no float', function()
  add_two_comments()
  qf.delete_comment({ 1, 1 })
  qf.delete_comment({ 3, 3 })
  -- Live comments on the trash rows' lines, so only the list decides
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE')
  qf.show_trash()
  assert.equals(vim.fn.getqflist({ title = 0 }).title, 'Review trash', 'trash list current')
  navigate('cc 1')
  navigate('cnext')
  assert.length(floats(), 0, 'no float open')
  reset_nav()
  qf.clear_review()
end)
qf.clear_review()
test_helper.cleanup_test_environment()

return assert
