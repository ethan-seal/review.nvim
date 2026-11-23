-- Tests for the review trash (:ReviewTrash) and its Telescope picker
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local utils = require('quickfix-review.utils')

print('\nRunning review trash tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\nline 4\n')
local abs = vim.fn.fnamemodify(test_file, ':p')
local file_buf = vim.api.nvim_get_current_buf()

-- Two comments, on lines 1 and 3, with the file window current, in a fresh
-- review (a clear would leave its comments in the trash)
local function add_two_comments()
  test_helper.remove_storage()
  qf.clear_review()
  vim.cmd('only')
  vim.api.nvim_set_current_buf(file_buf)
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE')
end

-- The floating windows open now
local function floats()
  local found = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then table.insert(found, win) end
  end
  return found
end

local function has_sign_on_line(lnum)
  return #vim.api.nvim_buf_get_extmarks(file_buf, utils.get_ns_id(), { lnum - 1, 0 }, { lnum - 1, -1 }, {}) > 0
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

-- A stand-in for Telescope. Its picker filters the finder's entries by the
-- prompt (a plain substring of the ordinal), in finder order, selects the
-- first after each sort, then runs the completion callbacks, as Telescope
-- does. body(state) runs with it loaded; state.picker is the last picker
-- made and state.made counts them.
local MODS = { 'telescope', 'telescope.pickers', 'telescope.finders', 'telescope.sorters', 'telescope.config',
  'telescope.actions', 'telescope.actions.state' }
local function with_telescope(body)
  local state = { made = 0 }
  local Picker = {}
  Picker.__index = Picker
  local function sort(p)
    p.results = {}
    for _, r in ipairs(p.finder.results) do
      local e = p.finder.entry_maker(r)
      if e.ordinal:find(p.prompt, 1, true) then table.insert(p.results, e) end
    end
    p.sel = math.min(1, #p.results)
    for _, cb in ipairs(p.callbacks) do cb(p) end
  end
  function Picker:find()
    self.bufnr = vim.api.nvim_create_buf(false, true)
    self.spec.attach_mappings(self.bufnr, function() end)
    sort(self)
  end
  function Picker:refresh(finder, opts)
    assert.equals(opts and opts.reset_prompt, false, 'refresh keeps the prompt')
    self.finder = finder
    self.refreshes = self.refreshes + 1
    sort(self)
  end
  -- Rows as Telescope numbers them, descending: index i is row max_results - i;
  -- set_selection wraps an out-of-range row to the other end (cycle scroller)
  function Picker:get_selection() return self.results[self.sel] end
  function Picker:get_selection_row() return self.max_results - self.sel end
  function Picker:get_index(row) return self.max_results - row end
  function Picker:get_row(index) return self.max_results - index end
  function Picker:set_selection(row)
    local shown = math.min(#self.results, self.max_results)
    local i = self.max_results - row
    if i > shown then i = 1 elseif i < 1 then i = shown end
    self.sel = i
  end
  function Picker:register_completion_callback(cb) table.insert(self.callbacks, cb) end
  -- Test controls
  function Picker:type(s) self.prompt = s sort(self) end
  function Picker:select(id)
    for i, e in ipairs(self.results) do if e.value == id then self.sel = i return end end
    error('no row for ' .. id)
  end
  function Picker:ids() return vim.tbl_map(function(e) return e.value end, self.results) end
  function Picker:selected_id() local e = self:get_selection() return e and e.value end
  function Picker:enter() self.on_enter() end
  function Picker:close() vim.api.nvim_buf_delete(self.bufnr, { force = true }) end
  -- Wait for the redraw queued after `n` refreshes
  function Picker:settle(n)
    vim.wait(200, function() return self.refreshes > n end)
  end

  local stubs = {
    telescope = {},
    ['telescope.pickers'] = { new = function(_, spec)
      state.made = state.made + 1
      local p = setmetatable({ spec = spec, finder = spec.finder, prompt = '', results = {}, sel = 0,
        callbacks = {}, refreshes = 0, max_results = state.max_results or 100 }, Picker)
      p.manager = { iter = function()
        local i = 0
        return function() i = i + 1 return p.results[i] end
      end }
      state.picker = p
      return p
    end },
    ['telescope.finders'] = { new_table = function(t) return t end },
    ['telescope.sorters'] = {},
    ['telescope.config'] = { values = {
      generic_sorter = function() return {} end,
      grep_previewer = function() return {} end,
    } },
    ['telescope.actions'] = {
      select_default = { replace = function(_, fn) state.picker.on_enter = fn end },
      close = function() end,
    },
    ['telescope.actions.state'] = { get_selected_entry = function() return state.picker:get_selection() end },
  }
  for _, m in ipairs(MODS) do package.loaded[m] = stubs[m] end
  local ok, err = pcall(body, state)
  if state.picker and state.picker.bufnr and vim.api.nvim_buf_is_valid(state.picker.bufnr) then
    state.picker:close()
  end
  for _, m in ipairs(MODS) do package.loaded[m] = nil end
  if not ok then error(err, 0) end
end

assert.run_test(':ReviewTrash lists deleted comments newest first and leaves the quickfix list alone', function()
  add_two_comments()
  vim.fn.setqflist({}, ' ', { title = 'mine', items = { { filename = abs, lnum = 2, text = 'user entry' } } })
  local before = vim.fn.getqflist({ id = 0, title = 0, items = 0, nr = '$' })
  local ids = {}
  for i, c in ipairs(qf.comments()) do ids[i] = c.id end
  qf.delete_comment({ 1, 1 })
  qf.delete_comment({ 3, 3 })
  local live = vim.deepcopy(qf.comments())

  with_telescope(function(state)
    qf.show_trash()
    local p = state.picker
    assert.equals(p.spec.prompt_title, 'Review trash', 'titled')
    assert.equals(p.prompt, '', 'empty prompt')
    assert.truthy(vim.deep_equal(p:ids(), { ids[2], ids[1] }), 'newest deletion first')
    assert.equals(p:selected_id(), ids[2], 'newest selected')
    local row = p.results[1]
    assert.equals(row.lnum, 3, 'at its line')
    assert.truthy(row.display:find('^' .. vim.pesc(vim.fn.fnamemodify(abs, ':.')) .. ':3: %d+%-%d+%-%d+ %d+:%d+ delete ISSUE: '),
      'path:line: time delete TYPE: ' .. row.display)
    assert.truthy(row.display:find('[' .. ids[2] .. ']', 1, true), 'id shown: ' .. row.display)
    assert.equals(row.ordinal, row.display, 'searched by path, text and id')
  end)
  assert.truthy(vim.deep_equal(qf.comments(), live), 'the review is unchanged')
  local after = vim.fn.getqflist({ id = 0, title = 0, items = 0, nr = '$' })
  assert.equals(after.id, before.id, 'user list still current')
  assert.equals(after.nr, before.nr, 'no list added')
  assert.equals(after.title, 'mine', 'its title unchanged')
  assert.equals(#after.items, 1, 'its entries unchanged')
  vim.fn.setqflist({}, 'f')
  qf.clear_review()
end)

assert.run_test(':ReviewTrash shows ? for a removal whose ts is not a number', function()
  add_two_comments()
  local id = qf.comments()[1].id
  local fh = io.open(test_helper.segment_path(1), 'ab')
  fh:write(vim.json.encode({ op = 'delete', id = id, eid = 'foreign-1', ts = 'x' }) .. '\n')
  fh:close()
  with_telescope(function(state)
    local ok, err = pcall(qf.show_trash)
    assert.truthy(ok, 'no error: ' .. tostring(err))
    local row = state.picker.results[1]
    assert.equals(row.value, id, 'the deleted comment')
    assert.truthy(row.display:find(':1: %? delete'), 'time shown as ?: ' .. row.display)
  end)
  qf.clear_review()
end)

assert.run_test('browsing the trash picker opens no comment float', function()
  add_two_comments()
  qf.delete_comment({ 1, 1 })
  qf.delete_comment({ 3, 3 })
  -- Live comments on the trash rows' lines, so only the picker decides
  vim.fn.cursor(1, 1)
  qf.add_comment('NOTE')
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE')
  with_telescope(function(state)
    qf.show_trash()
    local p = state.picker
    for i = 1, #p.results do
      p.sel = i
      vim.api.nvim_exec_autocmds('CursorMoved', {})
      vim.wait(50, function() return #floats() > 0 end)
      assert.length(floats(), 0, 'no float open on row ' .. i)
    end
  end)
  qf.clear_review()
end)

assert.run_test('another Neovim\'s delete shows in a filtered picker on FocusGained', function()
  add_two_comments()
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local c1, c3, c2 = qf.comments()[1].id, qf.comments()[2].id, qf.comments()[3].id
  qf.delete_comment({ 1, 1 })
  with_telescope(function(state)
    qf.show_trash()
    local p = state.picker
    p:type('NOTE')
    p:select(c1)
    other(string.format('assert(store.remove(%q) == 1)', c2))
    assert.truthy(has_sign_on_line(2), 'sign there before the sync')
    local n = p.refreshes
    vim.api.nvim_exec_autocmds('FocusGained', {})
    p:settle(n)
    assert.truthy(p.refreshes > n, 'redrawn')
    assert.equals(p.refreshes, n + 1, 'once')
    assert.equals(p.prompt, 'NOTE', 'prompt kept')
    assert.truthy(vim.deep_equal(p:ids(), { c2, c1 }), 'the new row, newest first: ' .. vim.inspect(p:ids()))
    assert.equals(p:selected_id(), c1, 'selection kept')
    assert.falsy(has_sign_on_line(2), 'signs refreshed too')
    assert.truthy(has_sign_on_line(3), 'other signs kept')
    assert.falsy(vim.tbl_contains(p:ids(), c3), 'live comment not listed')
  end)
  qf.clear_review()
end)

assert.run_test('a redraw keeps the selection within the rows Telescope shows', function()
  add_two_comments()
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local c1, c3, c2 = qf.comments()[1].id, qf.comments()[2].id, qf.comments()[3].id
  qf.delete_comment({ 1, 1 })
  qf.delete_comment({ 3, 3 })
  with_telescope(function(state)
    state.max_results = 2
    qf.show_trash()
    local p = state.picker
    p:type('delete')
    assert.truthy(vim.deep_equal(p:ids(), { c3, c1 }), 'two rows: ' .. vim.inspect(p:ids()))
    p:select(c1)
    assert.equals(p.sel, 2, 'last visible row selected')
    other(string.format('assert(store.remove(%q) == 1)', c2))
    local n = p.refreshes
    vim.api.nvim_exec_autocmds('FocusGained', {})
    p:settle(n)
    assert.truthy(vim.deep_equal(p:ids(), { c2, c3, c1 }), 'new row first: ' .. vim.inspect(p:ids()))
    assert.equals(p.sel, 2, 'still the last visible row, not wrapped to the first')
    assert.equals(p:selected_id(), c3, 'the row nearest the old selection')
  end)
  qf.clear_review()
end)

assert.run_test('Enter restores the selected comment and keeps the picker and prompt', function()
  add_two_comments()
  local c1, c3 = qf.comments()[1].id, qf.comments()[2].id
  qf.delete_comment({ 1, 1 })
  qf.delete_comment({ 3, 3 })
  with_telescope(function(state)
    qf.show_trash()
    local p = state.picker
    p:type('delete')
    p:select(c1)
    local n = p.refreshes
    local printed = capture(function() p:enter() end)
    assert.truthy(vim.tbl_contains(printed, 'Restored 1 comment(s)'), 'restored: ' .. vim.inspect(printed))
    assert.truthy(vim.tbl_contains(vim.tbl_map(function(c) return c.id end, qf.comments()), c1), 'live again')
    p:settle(n)
    assert.truthy(vim.api.nvim_buf_is_valid(p.bufnr), 'picker still open')
    assert.equals(p.prompt, 'delete', 'prompt kept')
    assert.truthy(vim.deep_equal(p:ids(), { c3 }), 'its row gone')
    assert.equals(p:selected_id(), c3, 'nearest row selected')

    -- Another Neovim restores it first: the existing message, the row dropped
    other(string.format('assert(store.restore({ %q }))', c3))
    n = p.refreshes
    printed = capture(function() p:enter() end)
    assert.truthy(vim.tbl_contains(printed, 'Comment ' .. c3 .. ' is already live'),
      'says so: ' .. vim.inspect(printed))
    p:settle(n)
    assert.length(p:ids(), 0, 'stale row dropped')
    assert.equals(p:selected_id(), nil, 'nothing selected')
  end)
  qf.clear_review()
end)

assert.run_test('Enter on a row of another project refreshes instead of restoring', function()
  add_two_comments()
  local c1 = qf.comments()[1].id
  qf.delete_comment({ 1, 1 })
  with_telescope(function(state)
    qf.show_trash()
    local p = state.picker
    p.results[1].journal = '/elsewhere/events'
    local n = p.refreshes
    local printed = capture(function() p:enter() end)
    assert.length(printed, 0, 'no restore message: ' .. vim.inspect(printed))
    assert.falsy(vim.tbl_contains(vim.tbl_map(function(c) return c.id end, qf.comments()), c1), 'not restored')
    p:settle(n)
    assert.truthy(vim.deep_equal(p:ids(), { c1 }), 'the current review\'s rows')
  end)
  qf.clear_review()
end)

assert.run_test('an empty trash opens no picker; without Telescope one warning', function()
  qf.clear_review()
  test_helper.remove_storage()
  with_telescope(function(state)
    local printed = capture(function() qf.show_trash() end)
    assert.truthy(vim.tbl_contains(printed, 'The review trash is empty'), 'says so: ' .. vim.inspect(printed))
    assert.equals(state.made, 0, 'no picker')
  end)

  add_two_comments()
  qf.delete_comment({ 1, 1 })
  package.loaded.telescope = nil
  package.preload.telescope = function() error('not installed') end
  local ok, printed, notified = pcall(capture, function() qf.show_trash() end)
  package.preload.telescope = nil
  assert.truthy(ok, 'no error: ' .. tostring(printed))
  assert.length(notified, 1, 'one warning')
  assert.equals(notified[1].msg, 'quickfix-review: Telescope is not installed', 'the warning')
  assert.equals(notified[1].level, vim.log.levels.WARN, 'at WARN')
  qf.clear_review()
end)

assert.run_test('a sync after the picker closes does not refresh it', function()
  add_two_comments()
  local c3 = qf.comments()[2].id
  qf.delete_comment({ 1, 1 })
  with_telescope(function(state)
    qf.show_trash()
    local p = state.picker
    p:close()
    other(string.format('assert(store.remove(%q) == 1)', c3))
    vim.api.nvim_exec_autocmds('FocusGained', {})
    p:settle(0)
    assert.equals(p.refreshes, 0, 'not refreshed')
    assert.falsy(has_sign_on_line(3), 'the sync still ran')
  end)
  qf.clear_review()
end)

assert.run_test('with the trash picker open, a shifted file read and written through autowrite', function()
  add_two_comments()
  qf.delete_comment({ 1, 1 })
  local path = vim.fn.tempname() .. '-aw.txt'
  vim.fn.writefile({ 'a', 'b', 'c', 'd', 'e' }, path)
  local ok, err = pcall(function()
    vim.cmd('edit ' .. vim.fn.fnameescape(path))
    vim.fn.cursor(3, 1)
    qf.add_comment('ISSUE')
    vim.api.nvim_set_current_buf(file_buf)
    vim.cmd('bwipeout! ' .. vim.fn.bufnr(path))
    vim.fn.writefile({ 'x', 'y', 'a', 'b', 'c', 'd', 'e' }, path)
    local function signs_on(buf, lnum)
      return #vim.api.nvim_buf_get_extmarks(buf, utils.get_ns_id(), { lnum - 1, 0 }, { lnum - 1, -1 }, {})
    end
    with_telescope(function(state)
      qf.show_trash()
      local p = state.picker
      local trash = p:ids()
      vim.cmd('edit ' .. vim.fn.fnameescape(path))
      local buf = vim.api.nvim_get_current_buf()
      assert.equals(signs_on(buf, 5), 1, 'sign follows the shift on read')
      -- 'hidden' (on by default) would hide the buffer instead of writing it
      vim.o.autowrite, vim.o.hidden = true, false
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'top' })
      vim.cmd('buffer ' .. file_buf)
      assert.falsy(vim.bo[buf].modified, 'written through autowrite')
      assert.equals(vim.fn.readfile(path)[1], 'top', 'on disk')
      vim.wait(50, function() return false end)
      assert.equals(signs_on(buf, 6), 1, 'sign on the new line')
      assert.truthy(vim.api.nvim_buf_is_valid(p.bufnr), 'picker still open')
      assert.truthy(vim.deep_equal(p:ids(), trash), 'picker rows unchanged')
      vim.cmd('buffer ' .. buf)
      vim.fn.cursor(1, 1)
      qf.jump_comment(1)
      assert.equals(vim.fn.line('.'), 6, ']r reaches the new line')
      vim.api.nvim_exec_autocmds('CursorMoved', {})
    end)
  end)
  vim.o.autowrite, vim.o.hidden = false, true
  vim.api.nvim_set_current_buf(file_buf)
  pcall(vim.cmd, 'bwipeout! ' .. vim.fn.fnameescape(path))
  os.remove(path)
  qf.clear_review()
  if not ok then error(err, 0) end
end)

qf.clear_review()
test_helper.cleanup_test_environment()

return assert
