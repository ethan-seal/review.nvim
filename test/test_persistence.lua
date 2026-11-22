-- Tests for persistence: the review lives in the plugin, every change is
-- appended to its event log on disk, and the quickfix list is only a view of it
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning persistence tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file([[
line 1
line 2
line 3
line 4
line 5
]])

local storage_file = test_helper.storage_file
-- Segment 1 of the review's journal (the only one: nothing here is large
-- enough to seal it)
local log_file = test_helper.segment_path(1)

local function reset()
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  qf.clear_review()
end

-- The live comments in the log of `path` (default: the test storage file)
local function saved(path)
  return test_helper.saved(test_helper.events_path(path))
end

-- A version 2 file holding these comments
local function envelope(list)
  return vim.json.encode({ version = 2, comments = list })
end

-- Simulate quitting and reopening Neovim: drop every module and set up again
local function restart(path)
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  local fresh = require('quickfix-review')
  fresh.setup({ storage_file = path or storage_file })
  return fresh
end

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

local function errors_mentioning(calls, text)
  local found = {}
  for _, c in ipairs(calls) do
    if c.level == vim.log.levels.ERROR and c.msg:find(text, 1, true) then table.insert(found, c) end
  end
  return found
end

-- The warnings among the recorded calls that mention every one of the texts
local function warnings_mentioning(calls, ...)
  local texts = { ... }
  local found = {}
  for _, c in ipairs(calls) do
    local all = c.level == vim.log.levels.WARN
    for _, text in ipairs(texts) do
      all = all and c.msg:find(text, 1, true) ~= nil
    end
    if all then table.insert(found, c) end
  end
  return found
end

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  assert.truthy(fh, 'can open ' .. path)
  local content = fh:read('*a')
  fh:close()
  return content
end

assert.run_test('every change is written through to disk', function()
  reset()
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE')

  local list = saved()
  assert.length(list, 1, 'comment saved as it was added')
  assert.equals(list[1].lnum, 3, 'correct line number')
  assert.equals(list[1].kind, 'issue', 'correct comment type')

  qf.delete_comment({ 3, 3 })
  assert.length(saved(), 0, 'deletion saved')
  assert.length(test_helper.log_ops(log_file, 'delete'), 1, 'as a delete event')
  assert.equals(vim.fn.filereadable(storage_file), 0, 'no comments.json written')
  assert.equals(vim.fn.glob(storage_file .. '*.tmp.*'), '', 'no temp files left behind')
  assert.falsy(require('quickfix-review.store.lock').held(test_helper.flock_path()), 'no lock left behind')
end)

assert.run_test('storage_file mode writes absolute filenames (one file may hold several projects)', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local list = saved()
  assert.length(list, 1, 'comment saved')
  assert.equals(list[1].filename:sub(1, 1), '/', 'the logged filename is absolute')
  assert.equals(vim.uv.fs_realpath(list[1].filename), vim.uv.fs_realpath(test_file), 'naming the file')
end)

assert.run_test('comments survive a restart', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  qf.add_comment('NOTE', { 2, 4 })

  qf = restart()

  local list = qf.comments()
  assert.length(list, 2, 'comments loaded at setup')
  assert.equals(list[2].lnum, 2, 'start line preserved')
  assert.equals(list[2].end_lnum, 4, 'end line preserved')
end)

assert.run_test('adding after a restart keeps earlier comments', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')

  qf = restart()
  vim.fn.cursor(5, 1)
  qf.add_comment('NOTE')

  assert.length(saved(), 2, 'earlier comment not overwritten')
end)

assert.run_test('replacing the quickfix list does not touch the review', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  qf.load_review()

  -- What LSP references or :grep would do
  vim.fn.setqflist({ { filename = test_file, lnum = 2, text = 'lsp reference' } }, 'r')
  vim.fn.setqflist({ { filename = test_file, lnum = 4, text = 'grep hit' } }, ' ')

  vim.fn.cursor(5, 1)
  qf.add_comment('NOTE')

  local list = saved()
  assert.length(list, 2, 'only review comments saved')
  assert.equals(list[1].kind, 'issue', 'first comment intact')
  assert.equals(list[2].kind, 'note', 'second comment intact')
  assert.equals(vim.fn.getqflist()[1].text, 'grep hit', 'other quickfix list left alone')
end)

assert.run_test('review commands and load_review leave the quickfix and location lists alone', function()
  reset()
  vim.fn.setqflist({}, 'f')
  vim.fn.setqflist({ { filename = test_file, lnum = 1, text = 'older list' } }, ' ')
  vim.fn.setqflist({ { filename = test_file, lnum = 1, text = 'one' }, { filename = test_file, lnum = 4, text = 'two' } }, ' ')
  vim.fn.setqflist({}, 'a', { idx = 2 })
  vim.fn.setloclist(0, { { filename = test_file, lnum = 3, text = 'loc' } }, ' ')
  local function lists()
    local q = vim.fn.getqflist({ id = 0, idx = 0, nr = 0, items = 0 })
    local stack = vim.fn.getqflist({ nr = '$' }).nr
    local l = vim.fn.getloclist(0, { id = 0, idx = 0, nr = 0, items = 0 })
    return { q.id, q.idx, q.nr, #q.items, stack, l.id, l.idx, l.nr, #l.items }
  end
  local before = lists()

  vim.fn.cursor(2, 1)
  qf.add_comment('SUGGESTION')
  qf.load_review()
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE')
  qf.delete_comment({ 3, 3 })
  qf.restore_comment()
  qf.load_review()

  assert.truthy(vim.deep_equal(lists(), before), 'lists, selection and history unchanged: '
    .. vim.inspect(lists()) .. ' vs ' .. vim.inspect(before))
  assert.length(qf.comments(), 2, 'review loaded')
  vim.fn.setqflist({}, 'f')
  vim.fn.setloclist(0, {}, 'f')
end)

assert.run_test('changes made on disk are picked up', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')

  -- Another Neovim appends to the log
  local log = require('quickfix-review.log')
  assert.truthy(log.append(log_file, { log.event('add', { comment = {
    id = '00000000000000e1', filename = vim.fn.fnamemodify(test_file, ':p'), lnum = 4, end_lnum = 4,
    kind = 'note', body = 'from elsewhere', created_at = 1700000000,
  } }) }), 'appended')

  assert.length(qf.comments(), 2, 'external comment visible')
  vim.fn.cursor(5, 1)
  qf.add_comment('PRAISE')
  assert.length(saved(), 3, 'external comment kept when adding')
end)

assert.run_test('clearing persists', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  qf.clear_review()

  assert.length(saved(), 0, 'cleared on disk')
  assert.length(test_helper.log_ops(log_file, 'clear'), 1, 'as a clear event')
  qf = restart()
  assert.length(qf.comments(), 0, 'still cleared after restart')
  local trash = vim.tbl_values(require('quickfix-review.store').trash())
  assert.length(trash, 1, 'the cleared comment is in the trash')
  assert.equals(trash[1].kind, 'issue', 'with its content')
end)

assert.run_test('an existing storage_file JSON is ignored: empty review, no notice, the file untouched', function()
  reset()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  local json = envelope({
    { id = '00000000000000e1', filename = abs, lnum = 1, end_lnum = 1, kind = 'issue', body = 'old',
      created_at = 1700000000 },
  })
  local fh = io.open(storage_file, 'wb')
  fh:write(json)
  fh:close()

  local calls = capture_notify(function()
    qf = restart()
    assert.length(qf.comments(), 0, 'an empty review')
  end)
  assert.length(calls, 0, 'no notification: ' .. vim.inspect(calls))
  assert.equals(read_bytes(storage_file), json, 'file untouched')
  assert.falsy(vim.uv.fs_stat(log_file), 'no journal written')

  calls = capture_notify(function()
    vim.fn.cursor(2, 1)
    qf.add_comment('NOTE')
    vim.api.nvim_exec_autocmds('CursorHold', {})
    qf.comments()
  end)
  assert.length(errors_mentioning(calls, ''), 0, 'no error: ' .. vim.inspect(calls))
  local on_disk = saved()
  assert.length(on_disk, 1, 'the journal holds only the new comment')
  assert.equals(on_disk[1].lnum, 2, 'the new one')
  assert.length(test_helper.log_ops(log_file, 'import'), 0, 'no import event')
  qf = restart()
  assert.length(qf.comments(), 1, 'one comment after a restart')
  assert.equals(read_bytes(storage_file), json, 'file still untouched')
  assert.equals(vim.fn.filereadable(storage_file .. '.pre-log.bak'), 0, 'not renamed')
  os.remove(storage_file)
end)

assert.run_test('a historical import is skipped on load; adds load, across a restart', function()
  reset()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  local function rec(id, lnum, body)
    return { id = id, filename = abs, lnum = lnum, end_lnum = lnum, kind = 'note', body = body,
      created_at = 1700000000 }
  end
  test_helper.seed_journal({
    test_helper.add_line(rec('00000000000000a1', 1, 'first'), 1),
    string.format('{"op":"import","eid":"seed-imp","ts":2,"source_sha256":"%s","comments":[%s,%s]}', ('0'):rep(64),
      vim.json.encode(rec('00000000000000b1', 2, 'imported1')),
      vim.json.encode(rec('00000000000000b2', 3, 'imported2'))),
    test_helper.add_line(rec('00000000000000a2', 4, 'second'), 3),
  })
  local function bodies()
    return table.concat(vim.tbl_map(function(c) return c.body end, qf.comments()), ',')
  end
  local calls = capture_notify(function() qf = restart() end)
  assert.equals(bodies(), 'first,second', 'only the ordinary adds')
  assert.length(calls, 0, 'no notice')
  local ops = {}
  for _, r in ipairs(qf.history_rows('')) do ops[#ops + 1] = r.op end
  assert.truthy(table.concat(ops, ','):find('import', 1, true), ':ReviewHistory shows the import: '
    .. table.concat(ops, ','))
  vim.fn.cursor(5, 1)
  qf.add_comment('NOTE')
  qf = restart()
  assert.length(qf.comments(), 3, 'three after another add and a restart')
end)

assert.run_test('a failed save leaves the file intact', function()
  local uv = vim.uv or vim.loop
  if uv.getuid and uv.getuid() == 0 then
    print('  (skipped: running as root ignores directory permissions)')
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local path = dir .. '/review.json'
  local log_path = test_helper.segment_path(1, path)

  local ok, err = pcall(function()
    qf = restart(path)
    assert.truthy(require('quickfix-review.store').add({ id = '0123456789abcdef',
      filename = vim.fn.fnamemodify(test_file, ':p'), lnum = 2, end_lnum = 2, kind = 'note', body = 'seeded' }),
      'seeded')
    local logged = read_bytes(log_path)
    vim.fn.setfperm(dir, 'r-xr-xr-x')
    -- The lock file is kept open, not created, so a read-only dir alone no
    -- longer fails the change: the log is made read-only too
    vim.fn.setfperm(log_path, 'r--r--r--')

    local calls = capture_notify(function()
      vim.fn.cursor(1, 1)
      qf.add_comment('ISSUE')
    end)

    assert.equals(read_bytes(log_path), logged, 'log byte-identical')
    assert.truthy(#errors_mentioning(calls, path) >= 1, 'error notified with the path')
    assert.equals(vim.fn.glob(path .. '.tmp.*'), '', 'no temp files left behind')
    local list = qf.comments()
    assert.length(list, 1, 'failed change not kept in memory')
    assert.equals(list[1].body, 'seeded', 'memory matches disk')

    vim.fn.setfperm(dir, 'rwxr-xr-x')
    vim.fn.setfperm(log_path, 'rw-r--r--')
    vim.fn.cursor(3, 1)
    qf.add_comment('ISSUE')
    local on_disk = saved(path)
    assert.length(on_disk, 2, 'saving works again once writable')
    assert.equals(vim.fn.glob(path .. '.tmp.*'), '', 'no temp files after recovering')
  end)

  vim.fn.setfperm(dir, 'rwxr-xr-x')
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- Run fn with print replaced by a recorder; returns the printed lines
local function capture_print(fn)
  local lines = {}
  local original = _G.print
  _G.print = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    table.insert(lines, table.concat(parts, ' '))
  end
  local ok, err = pcall(fn)
  _G.print = original
  if not ok then error(err, 0) end
  return lines
end

local function any_mentions(list, text)
  for _, s in ipairs(list) do
    if (type(s) == 'table' and s.msg or s):find(text, 1, true) then return true end
  end
  return false
end

assert.run_test('an add into a read-only storage dir is not reported as added', function()
  local uv = vim.uv or vim.loop
  if uv.getuid and uv.getuid() == 0 then
    print('  (skipped: running as root ignores directory permissions)')
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local path = dir .. '/review.json'

  local ok, err = pcall(function()
    qf = restart(path)
    vim.fn.cursor(1, 1)
    qf.add_comment('NOTE')
    assert.length(qf.comments(), 1, 'seeded while writable')
    vim.fn.setfperm(dir, 'r-xr-xr-x')
    -- The lock file is kept open, not created, so a read-only dir alone no
    -- longer fails the change: the log is made read-only too
    vim.fn.setfperm(test_helper.segment_path(1, path), 'r--r--r--')

    local store = require('quickfix-review.store')
    local added, printed
    vim.fn.setreg('"', '')
    local calls = capture_notify(function()
      added = store.add({ filename = test_file, kind = 'note', body = 'direct', lnum = 2, end_lnum = 2 })
      vim.fn.cursor(3, 1)
      printed = capture_print(function() qf.add_comment('ISSUE') end)
    end)

    assert.equals(added, false, 'store.add returns false')
    assert.falsy(any_mentions(printed, 'added'), 'no "added" message: ' .. vim.inspect(printed))
    assert.truthy(#errors_mentioning(calls, dir) >= 1, 'error notified with the path')
    assert.truthy(any_mentions(calls, 'ISSUE comment was not added'), 'add_comment warns instead')
    assert.truthy(#warnings_mentioning(calls, 'ISSUE comment was not added', dir) >= 1,
      'the warning names the reason: ' .. vim.inspect(calls))
    assert.equals(vim.fn.getreg('"'), 'Test comment', 'the typed body is kept in the unnamed register')
    assert.length(qf.comments(), 1, 'count unchanged')
    assert.length(saved(path), 1, 'nothing written')
  end)

  vim.fn.setfperm(dir, 'rwxr-xr-x')
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

assert.run_test('a comments.json in an unwritable storage dir: an empty review, and an add fails to lock', function()
  local uv = vim.uv or vim.loop
  if uv.getuid and uv.getuid() == 0 then
    print('  (skipped: running as root ignores directory permissions)')
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local abs = vim.fn.fnamemodify(test_file, ':p')
  local json = envelope({
    { id = '00000000000000e1', filename = abs, lnum = 1, end_lnum = 1, kind = 'issue', body = 'one',
      created_at = 1700000000 },
  })
  local fh = io.open(dir .. '/comments.json', 'wb')
  fh:write(json)
  fh:close()
  vim.fn.setfperm(dir, 'r-xr-xr-x')

  local ok, err = pcall(function()
    local loaded = capture_notify(function()
      for name, _ in pairs(package.loaded) do
        if name:match('^quickfix%-review') then package.loaded[name] = nil end
      end
      qf = require('quickfix-review')
      qf.setup({ storage_dir = dir })
      assert.length(qf.comments(), 0, 'an empty review')
    end)
    assert.length(loaded, 0, 'no notification: ' .. vim.inspect(loaded))

    local store = require('quickfix-review.store')
    local added
    local calls = capture_notify(function()
      added = store.add({ filename = abs, kind = 'note', body = 'direct', lnum = 2, end_lnum = 2 })
    end)
    assert.equals(added, false, 'store.add returns false')
    assert.length(errors_mentioning(calls, 'Could not lock'), 1, 'one lock error: ' .. vim.inspect(calls))
    assert.length(errors_mentioning(calls, ''), 1, 'and no other error')
    assert.equals(read_bytes(dir .. '/comments.json'), json, 'file untouched')
  end)

  vim.fn.setfperm(dir, 'rwxr-xr-x')
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

assert.run_test('a change written to the log whose fsync failed is reported as made', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  assert.length(qf.comments(), 1, 'seeded')

  local store = require('quickfix-review.store')
  local log = require('quickfix-review.log')
  local original_append = log.append
  log.append = function(...)
    local _, _, landed = original_append(...)
    return false, 'fsync failed', landed
  end

  local ok, err = pcall(function()
    local added, updated, edited, removed, printed
    local calls = capture_notify(function()
      added = store.add({ filename = test_file, kind = 'note', body = 'direct', lnum = 4, end_lnum = 4 })
      local c = qf.comments()[1]
      updated = store.update({ { id = c.id, anchor = { sha = string.rep('a', 64), lnum = 5, end_lnum = 5 } } })
      edited = store.edit(c.id, 'edited body')
      removed = store.remove(qf.comments()[2].id)
      printed = capture_print(function()
        vim.fn.cursor(3, 1)
        qf.add_comment('NOTE')
      end)
    end)

    assert.equals(added, true, 'add returns true')
    assert.equals(updated, 1, 'update returns the count')
    assert.equals(edited, 'edited', 'edit returns edited')
    assert.equals(removed, 1, 'remove returns the count')
    assert.falsy(any_mentions(calls, 'not added'), 'no "not added": ' .. vim.inspect(calls))
    assert.falsy(any_mentions(calls, 'not edited'), 'no "not edited"')
    assert.falsy(any_mentions(calls, 'no comment was deleted'), 'no "no comment was deleted"')
    assert.length(errors_mentioning(calls, ''), 0, 'no error: ' .. vim.inspect(calls))
    assert.truthy(any_mentions(calls, 'may not be durable'), 'warns it may not be durable')
    assert.truthy(any_mentions(printed, 'added'), 'add_comment reports the add: ' .. vim.inspect(printed))
    local on_disk = saved()
    assert.length(on_disk, 2, 'first comment and the NOTE live')
    assert.equals(on_disk[1].body, 'edited body', 'edit applied')
    assert.equals(on_disk[1].lnum, 5, 're-anchored')
    assert.length(qf.comments(), 2, 'the list matches the log')
  end)

  log.append = original_append
  if not ok then error(err, 0) end
end)

-- Every window showing a comment editor float (edit.lua's open_editor)
local function editor_wins()
  local wins = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
    if name:match('^quickfix%-review://edit/') then table.insert(wins, win) end
  end
  return wins
end

local function close_editors()
  for _, win in ipairs(editor_wins()) do pcall(vim.api.nvim_win_close, win, true) end
end

-- Edit the comment under the cursor in its editor float: these lines, saved
-- with <CR>. Returns the float's window and buffer (still open if the save
-- failed).
local function edit_in_float(lines)
  require('quickfix-review').edit_comment()
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  assert.truthy(vim.api.nvim_buf_get_name(buf):match('^quickfix%-review://edit/'), 'editor float opened')
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_feedkeys(vim.keycode('<CR>'), 'x', false)
  return win, buf
end

assert.run_test('a failed log append is reported as a failure by every change', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  assert.length(qf.comments(), 1, 'seeded')

  local store = require('quickfix-review.store')
  local log = require('quickfix-review.log')
  local original_append = log.append
  log.append = function() return false, 'short write (0 of 10 bytes)' end

  local ok, err = pcall(function()
    local added, removed, updated, edited, cleared, printed
    local calls = capture_notify(function()
      added = store.add({ filename = test_file, kind = 'note', body = 'direct', lnum = 4, end_lnum = 4 })
      local c = qf.comments()[1]
      updated = store.update({ { id = c.id, anchor = { sha = string.rep('a', 64), lnum = 5, end_lnum = 5 } } })
      edited = store.edit(c.id, 'not saved')
      cleared = store.clear()
      removed = store.remove(c.id)
      printed = capture_print(function()
        vim.fn.cursor(2, 1)
        local eok, eerr = pcall(function()
          local win = edit_in_float({ 'edited body' })
          assert.truthy(vim.api.nvim_win_is_valid(win), 'editor float stays open after the failed save')
        end)
        close_editors()
        if not eok then error(eerr, 0) end
        vim.fn.cursor(4, 1)
        qf.add_comment('NOTE')
        qf.delete_comment({ 2, 2 })
      end)
    end)

    assert.equals(added, false, 'add returns false')
    assert.equals(updated, nil, 'update returns nil')
    assert.equals(edited, nil, 'edit returns nil')
    assert.falsy(any_mentions(printed, 'edited'), 'no "edited" message: ' .. vim.inspect(printed))
    assert.truthy(any_mentions(calls, 'the comment was not edited'), 'edit reports the failure')
    assert.equals(qf.comments()[1].body, 'Test comment', 'body unchanged')
    assert.equals(cleared, nil, 'clear returns nil')
    assert.equals(removed, nil, 'remove returns nil')
    assert.falsy(any_mentions(printed, 'added'), 'no "added" message: ' .. vim.inspect(printed))
    assert.falsy(any_mentions(printed, 'Deleted'), 'no "Deleted" message: ' .. vim.inspect(printed))
    assert.truthy(#errors_mentioning(calls, 'short write') >= 1, 'the write error is notified')
    assert.truthy(any_mentions(calls, 'no comment was deleted'), 'delete reports the failure')
    local list = qf.comments()
    assert.length(list, 1, 'comment still listed')
    assert.equals(list[1].lnum, 2, 'not re-anchored')
    assert.length(saved(), 1, 'log unchanged')
  end)

  log.append = original_append
  if not ok then error(err, 0) end
end)

assert.run_test('a failed add keeps the typed body in the unnamed register and names the reason', function()
  reset()
  vim.fn.cursor(2, 1)
  local store = require('quickfix-review.store')
  local original_add, original_input = store.add, vim.fn.input
  store.add = function() return false, 'Timed out waiting for the lock /x' end
  vim.fn.input = function() return 'a body worth keeping' end
  vim.fn.setreg('"', '')

  local ok, err = pcall(function()
    local printed
    local calls = capture_notify(function()
      printed = capture_print(function() qf.add_comment('ISSUE') end)
    end)
    assert.equals(vim.fn.getreg('"'), 'a body worth keeping', 'body in the unnamed register')
    assert.equals(vim.fn.histget('input', -1), 'a body worth keeping', 'body in the input history')
    assert.truthy(#warnings_mentioning(calls, 'ISSUE comment was not added', 'Timed out waiting for the lock /x',
      'the text is in register "') >= 1, 'the warning names the reason: ' .. vim.inspect(calls))
    assert.falsy(any_mentions(printed, 'added'), 'no "added" message: ' .. vim.inspect(printed))
    assert.length(qf.comments(), 0, 'nothing added')
  end)

  store.add, vim.fn.input = original_add, original_input
  if not ok then error(err, 0) end
end)

assert.run_test('a failed edit keeps the typed body in the unnamed register and names the reason', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  assert.length(qf.comments(), 1, 'seeded')

  local log = require('quickfix-review.log')
  local original_append = log.append
  log.append = function() return false, 'short write (0 of 10 bytes)' end
  vim.fn.setreg('"', '')

  local ok, err = pcall(function()
    local win, buf
    local calls = capture_notify(function()
      vim.fn.cursor(2, 1)
      win, buf = edit_in_float({ 'edited body' })
    end)
    assert.equals(vim.fn.getreg('"'), 'edited body', 'body in the unnamed register')
    assert.equals(vim.fn.histget('input', -1), 'edited body', 'body in the input history')
    assert.truthy(#warnings_mentioning(calls, 'the comment was not edited', 'short write') >= 1,
      'the warning names the reason: ' .. vim.inspect(calls))
    assert.truthy(vim.api.nvim_win_is_valid(win), 'editor float stays open')
    assert.equals(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'), 'edited body', 'with the text typed')
    close_editors()
    assert.equals(qf.comments()[1].body, 'Test comment', 'body unchanged')
  end)
  close_editors()

  log.append = original_append
  if not ok then error(err, 0) end
end)

assert.run_test('a failed save of a multi-line edit keeps real line breaks in the register and the float', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local store = require('quickfix-review.store')
  local id = qf.comments()[1].id
  assert.equals(store.edit(id, 'line one\nline two'), 'edited', 'made multi-line')

  local original_edit = store.edit
  store.edit = function() return nil, 'Timed out waiting for the lock /y' end
  vim.fn.setreg('"', '')

  local ok, err = pcall(function()
    local win, buf
    local calls = capture_notify(function()
      vim.fn.cursor(2, 1)
      win, buf = edit_in_float({ 'first', 'second' })
    end)
    assert.equals(vim.fn.getreg('"'), 'first\nsecond', 'the body with its line breaks in the unnamed register')
    assert.truthy(#warnings_mentioning(calls, 'the comment was not edited', 'Timed out waiting for the lock /y') >= 1,
      'the warning names the reason: ' .. vim.inspect(calls))
    assert.truthy(vim.api.nvim_win_is_valid(win), 'editor float stays open')
    assert.equals(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'), 'first\nsecond', 'with its lines')
  end)
  close_editors()

  store.edit = original_edit
  if not ok then error(err, 0) end
end)

assert.run_test('a delete only partly written does not claim nothing was deleted', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  vim.fn.cursor(4, 1)
  qf.add_comment('NOTE')
  assert.length(qf.comments(), 2, 'seeded')

  local log = require('quickfix-review.log')
  local original_append = log.append
  log.append = function(path, evs, mode)
    original_append(path, { evs[1] }, mode)
    return false, 'short write', 1
  end

  local ok, err = pcall(function()
    local printed
    local calls = capture_notify(function()
      printed = capture_print(function() qf.delete_comment({ 1, 5 }) end)
    end)
    assert.falsy(any_mentions(calls, 'no comment was deleted'), 'no "no comment was deleted": ' .. vim.inspect(calls))
    assert.truthy(#errors_mentioning(calls, 'may be incomplete') >= 1, 'the store says it may be incomplete')
    assert.truthy(any_mentions(calls, 'may not have been deleted'), 'delete says some may not have been')
    assert.falsy(any_mentions(printed, 'Deleted'), 'no "Deleted" message: ' .. vim.inspect(printed))
    assert.length(qf.comments(), 1, 'one deleted, as in the log')
    assert.length(saved(), 1, 'one left in the log')
  end)

  log.append = original_append
  if not ok then error(err, 0) end
end)

-- Start the review's journal with an add event of each record (raw JSON),
-- as an older version or another tool would have logged it
local function seed_logged(...)
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  local lines = {}
  for i, json in ipairs({ ... }) do lines[i] = test_helper.add_line(json, i) end
  test_helper.seed_journal(lines)
  qf = restart()
end

local function export_markdown()
  local config = require('quickfix-review.config')
  local content, err = require('quickfix-review.export').to_markdown(qf.comments(), config.options)
  assert.truthy(content, 'export succeeds: ' .. tostring(err))
  return content
end

assert.run_test('a logged end_lnum = 0 loads as a single line', function()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  seed_logged(string.format('{"id":"00000000000000b1","filename":%q,"lnum":5,"end_lnum":0,"kind":"issue",'
    .. '"body":"legacy","created_at":1700000000}', abs))

  assert.equals(qf.comments()[1].end_lnum, 5, 'end_lnum clamped to lnum')

  vim.cmd('edit ' .. test_file)
  local ok, err = pcall(vim.cmd, 'doautocmd BufEnter')
  assert.truthy(ok, 'BufEnter does not error: ' .. tostring(err))

  local md = export_markdown()
  assert.truthy(md:find('test_file.txt:5`', 1, true), 'export shows :5')
  assert.falsy(md:find(':5-0', 1, true), 'export does not show :5-0')

  qf.delete_comment({ 5, 5 })
  assert.length(qf.comments(), 0, 'delete on line 5 removes it')
  assert.length(saved(), 0, 'deletion saved')
end)

assert.run_test('a logged JSON null decodes as nil, even nested', function()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  seed_logged(string.format('{"id":"00000000000000b2","filename":%q,"lnum":2,"end_lnum":2,"kind":"note",'
    .. '"body":"logged","created_at":1700000000,'
    .. '"context":{"commit":null,"commit_short":null,"snippet":["   2  line 2"]}}', abs))

  local ctx = qf.comments()[1].context
  assert.equals(ctx.commit, nil, 'nested null commit is nil')
  assert.equals(ctx.commit_short, nil, 'nested null commit_short is nil')

  local md = export_markdown()
  assert.falsy(md:find('commit', 1, true), 'export has no commit line')
  assert.truthy(md:find('line 2', 1, true), 'snippet still exported')
end)

local function is_id(id)
  return type(id) == 'string' and #id == 16 and id:match('^%x+$') ~= nil
end

assert.run_test('adding a comment gives it a 16 hex char id', function()
  reset()
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE')

  local id = saved()[1].id
  assert.truthy(is_id(id), 'saved id is 16 hex chars: ' .. tostring(id))
  assert.equals(qf.comments()[1].id, id, 'memory has the same id')
  assert.equals(require('quickfix-review.store').get(id).id, id, 'store.get finds it')
end)

assert.run_test('two Neovim processes give their comments different ids', function()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  local ids = {}
  for i = 1, 2 do
    local file = vim.fn.tempname() .. '-ids-' .. i .. '.json'
    local result = vim.system({
      vim.v.progpath, '--headless', '--clean',
      '--cmd', 'set rtp^=' .. test_helper.root,
      '-c', string.format(
        'lua require("quickfix-review").setup({storage_file=%q}); '
          .. 'require("quickfix-review.store").add({filename=%q,lnum=1,kind="note",body="x"})', file, abs),
      '-c', 'qall!',
    }):wait()
    assert.equals(result.code, 0, 'child nvim exits cleanly: ' .. tostring(result.stderr))
    local list = saved(file)
    test_helper.remove_storage(file)
    assert.length(list, 1, 'child saved its comment')
    ids[i] = list[1].id
    assert.truthy(is_id(ids[i]), 'child id is 16 hex chars: ' .. tostring(ids[i]))
  end
  assert.not_equals(ids[1], ids[2], 'ids differ across processes')
end)

assert.run_test('two Neovims appending at once lose nothing and tear nothing', function()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  local file = vim.fn.tempname() .. '-concurrent.json'
  local script = vim.fn.tempname() .. '-writer.lua'
  -- Each writer adds 50 comments whose lines are over 8 KB, so a line is
  -- larger than any stdio buffer or pipe atomicity guarantee
  vim.fn.writefile({
    'local who = ...',
    string.format('require("quickfix-review").setup({ storage_file = %q })', file),
    'local store = require("quickfix-review.store")',
    'local ok = 0',
    'for i = 1, 50 do',
    string.format('  if store.add({ filename = %q, lnum = 1, kind = "note",', abs),
    '    body = who .. " " .. i .. " " .. string.rep("x", 9000) }) then ok = ok + 1 end',
    'end',
    'if ok ~= 50 then io.stderr:write("only " .. ok .. " adds succeeded\\n") vim.cmd("cquit 3") end',
  }, script)
  local function writer(who)
    return vim.system({
      vim.v.progpath, '--headless', '--clean',
      '--cmd', 'set rtp^=' .. test_helper.root,
      '-c', string.format('lua assert(loadfile(%q))(%q)', script, who),
      '-c', 'qall!',
    })
  end
  -- Both started before either is waited on
  local one, two = writer('one'), writer('two')
  local r1, r2 = one:wait(60000), two:wait(60000)
  local ok, err = pcall(function()
    assert.equals(r1.code, 0, 'writer one exits cleanly: ' .. tostring(r1.stderr))
    assert.equals(r2.code, 0, 'writer two exits cleanly: ' .. tostring(r2.stderr))

    local lines = vim.split(read_bytes(test_helper.segment_path(1, file)), '\n', { plain = true })
    assert.equals(lines[#lines], '', 'the log ends in a newline')
    table.remove(lines)
    assert.length(lines, 101, 'a header and 100 records')
    local eids, per_writer = {}, { one = 0, two = 0 }
    for i, line in ipairs(lines) do
      local decoded, ev = pcall(vim.json.decode, line)
      assert.truthy(decoded and type(ev) == 'table', 'line ' .. i .. ' decodes')
      if i == 1 then
        assert.equals(ev.op, 'header', 'first line is the header')
      else
        assert.equals(ev.op, 'add', 'line ' .. i .. ' is an add')
        assert.truthy(#line > 8192, 'line ' .. i .. ' is over 8 KB')
        assert.falsy(eids[ev.eid], 'eid ' .. tostring(ev.eid) .. ' is unique')
        eids[ev.eid] = true
        local who = ev.comment.body:match('^(%a+) ')
        per_writer[who] = per_writer[who] + 1
      end
    end
    assert.equals(per_writer.one, 50, 'all of writer one')
    assert.equals(per_writer.two, 50, 'all of writer two')
    assert.length(saved(file), 100, '100 live comments')
    assert.falsy(require('quickfix-review.store.lock').held(test_helper.flock_path(file)), 'no lock left behind')
  end)
  test_helper.remove_storage(file)
  os.remove(script)
  if not ok then error(err, 0) end
end)

assert.run_test('an unreadable line is warned about once on the first sync', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  local fh = io.open(log_file, 'ab')
  fh:write('garbage\n')
  fh:close()
  local calls = capture_notify(function()
    qf = restart()
    qf.comments()
  end)
  local unreadable = 0
  for _, c in ipairs(calls) do
    if c.level == vim.log.levels.WARN and c.msg:find('unreadable line', 1, true) then
      unreadable = unreadable + 1
    end
  end
  assert.equals(unreadable, 1, 'warned once: ' .. vim.inspect(calls))
  assert.length(qf.comments(), 1, 'the log is read')
end)

assert.run_test('a segment whose header is torn, with events after it, is refused and left alone', function()
  reset()
  local log = require('quickfix-review.log')
  local bytes = vim.json.encode(log.segment_header(log.new_journal_id(), 1)):sub(1, 20) .. '\n'
    .. vim.json.encode(log.event('add', { comment = { id = '00000000000000db' } })) .. '\n'
  vim.fn.mkdir(test_helper.events_path(), 'p')
  local fh = io.open(log_file, 'wb')
  fh:write(bytes)
  fh:close()
  local calls = capture_notify(function()
    qf = restart()
    qf.comments()
  end)
  local errs = errors_mentioning(calls, log_file)
  assert.length(errs, 1, 'one error naming the log: ' .. vim.inspect(calls))
  assert.truthy(errs[1].msg:find('will not be modified', 1, true), 'says it is refused: ' .. errs[1].msg)
  assert.equals(read_bytes(log_file), bytes, 'the log is left alone')
  os.remove(log_file)
  qf = restart()
end)

assert.run_test('an empty object round-trips as {}', function()
  local abs = vim.fn.fnamemodify(test_file, ':p')
  seed_logged(string.format('{"id":"00000000000000aa","filename":%q,"lnum":1,"end_lnum":1,"kind":"note",'
    .. '"body":"seeded","created_at":1700000000,"context":{}}', abs))
  assert.equals(type(qf.comments()[1].context), 'table', 'loads as a table')

  local bytes = read_bytes(log_file) -- the add of the seeded comment
  assert.truthy(bytes:find('"context":{}', 1, true), 'seeded {} logged as {}: ' .. bytes)
  assert.falsy(bytes:find('"context":[]', 1, true), 'not logged as []')
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE')
  qf = restart()
  assert.equals(type(qf.comments()[1].context), 'table', 'reloads as a table')

  reset()
  require('quickfix-review.store').add({ filename = abs, lnum = 2, kind = 'note', body = 'x', context = vim.empty_dict() })
  bytes = read_bytes(log_file)
  assert.truthy(bytes:find('"context":{}', 1, true), 'empty_dict logged as {}: ' .. bytes)
  assert.falsy(bytes:find('[]', 1, true), 'no [] in the log')
  qf = restart()
  assert.equals(type(qf.comments()[1].context), 'table', 'reloads as a table')
end)

assert.run_test('export.item_format is applied, and a bad one falls back with a warning', function()
  reset()
  vim.fn.cursor(3, 1)
  qf.add_comment('ISSUE')
  local export_opts = require('quickfix-review.config').options.export
  local original = export_opts.item_format
  local ok, err = pcall(function()
    export_opts.item_format = '%d) %s @ %s: %s'
    assert.truthy(export_markdown():find('1) ISSUE @ test_file.txt:3: Test comment', 1, true), 'custom format used')

    export_opts.item_format = '%d. [%s] %s:%d - %s' -- the old 5-placeholder shape
    local md
    local calls = capture_notify(function() md = export_markdown() end)
    assert.truthy(md:find('1. **[ISSUE]** `test_file.txt:3` - Test comment', 1, true), 'default format used')
    local warned = {}
    for _, c in ipairs(calls) do
      if c.level == vim.log.levels.WARN and c.msg:find('item_format', 1, true) then table.insert(warned, c.msg) end
    end
    assert.length(warned, 1, 'warned once')
    local default = require('quickfix-review.export').default_item_format
    assert.truthy(warned[1]:find('using the default ' .. vim.inspect(default), 1, true),
      'names the default format: ' .. warned[1])
    assert.falsy(warned[1]:find('1. **[ISSUE]**', 1, true), 'not a formatted line: ' .. warned[1])
  end)
  export_opts.item_format = original
  if not ok then error(err, 0) end
end)

assert.run_test('an export that cannot be written fails with a message', function()
  local uv = vim.uv or vim.loop
  if uv.getuid and uv.getuid() == 0 then
    print('  (skipped: running as root ignores directory permissions)')
    return
  end
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  vim.fn.setfperm(dir, 'r-xr-xr-x')
  local original_setreg = vim.fn.setreg
  vim.fn.setreg = function() end
  local ok, err = pcall(function()
    local out = dir .. '/review.md'
    local success, message = require('quickfix-review.export').to_clipboard_and_file('# x', out)
    assert.equals(success, false, 'reported as a failure')
    assert.truthy(message:find('could not write ' .. out, 1, true), 'message names the file: ' .. message)
    assert.equals(vim.fn.glob(dir .. '/*', true), '', 'no file or temp file left behind')
  end)
  vim.fn.setreg = original_setreg
  vim.fn.setfperm(dir, 'rwxr-xr-x')
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- Run fn with has('clipboard') forced to `clip` and setreg recording the
-- register it was given
local function with_clipboard(clip, fn)
  local original_has, original_setreg = vim.fn.has, vim.fn.setreg
  local regs = {}
  vim.fn.has = function(feature)
    if feature == 'clipboard' then return clip end
    return original_has(feature)
  end
  vim.fn.setreg = function(reg) table.insert(regs, reg) end
  local ok, err = pcall(fn, regs)
  vim.fn.has, vim.fn.setreg = original_has, original_setreg
  if not ok then error(err, 0) end
end

assert.run_test('export without a clipboard provider uses the unnamed register and says so', function()
  local export = require('quickfix-review.export')
  with_clipboard(0, function(regs)
    local success, message = export.to_clipboard_and_file('# x')
    assert.equals(success, true, 'succeeds')
    assert.equals(regs[1], '"', 'unnamed register used')
    assert.falsy(message:find('copied to clipboard', 1, true), 'does not claim the clipboard: ' .. message)
    assert.truthy(message:find('unnamed register', 1, true), 'names the register: ' .. message)

    local out = vim.fn.tempname() .. '.md'
    success, message = export.to_clipboard_and_file('# x', out)
    assert.equals(success, true, 'succeeds with a file')
    assert.equals(regs[2], '"', 'unnamed register used with a file')
    assert.falsy(message:find('to clipboard', 1, true), 'does not claim the clipboard: ' .. message)
    assert.truthy(message:find(out, 1, true), 'names the file: ' .. message)
    vim.fn.delete(out)
  end)
end)

assert.run_test('export with a clipboard provider uses the + register', function()
  local export = require('quickfix-review.export')
  with_clipboard(1, function(regs)
    local success, message = export.to_clipboard_and_file('# x')
    assert.equals(success, true, 'succeeds')
    assert.equals(regs[1], '+', 'clipboard register used')
    assert.equals(message, 'Review copied to clipboard', 'message')
  end)
end)

assert.run_test('history of one comment shows add, update, delete in order', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local id = qf.comments()[1].id
  vim.fn.cursor(4, 1)
  qf.add_comment('NOTE') -- another comment, not in this history
  assert.equals(require('quickfix-review.store').edit(id, 'new'), 'edited', 'body edited')
  qf.delete_comment({ 2, 2 })
  local rows = qf.history_rows(id)
  local ops = {}
  for i, r in ipairs(rows) do ops[i] = r.op end
  assert.equals(table.concat(ops, ','), 'add,update,delete', 'ops in order')
  assert.truthy(rows[2].text:find('body: Test comment -> new', 1, true), 'update shows prev -> set: ' .. rows[2].text)
  assert.equals(rows[1].kind, 'issue', 'kind shown')
  assert.truthy(rows[1].text:find('test_file.txt:2', 1, true), 'file:line shown: ' .. rows[1].text)
  assert.truthy(rows[1].text:find(id, 1, true), 'id shown')
  -- An update without prev shows only the new value
  local plain = require('quickfix-review.history').rows({
    { op = 'add', comment = { id = 'x', kind = 'note', filename = '/f', lnum = 1 }, ts = 0 },
    { op = 'update', id = 'x', set = { body = 'b' }, ts = 0 },
  }, 'x')
  assert.truthy(plain[2].text:find('body: b', 1, true), 'no prev: ' .. plain[2].text)
  -- Long bodies differing near their end show where they differ
  local long = string.rep('the same long start é ', 3)
  local edited = require('quickfix-review.history').rows({
    { op = 'add', comment = { id = 'x', kind = 'note', filename = '/f', lnum = 1 }, ts = 0 },
    { op = 'update', id = 'x', set = { body = long .. 'new end' }, prev = { body = long .. 'old end' }, ts = 0 },
  }, 'x')
  local etext = edited[2].text
  assert.truthy(etext:find('old end', 1, true) and etext:find('new end', 1, true), 'the difference shown: ' .. etext)
  assert.falsy(etext:gsub('[\194-\244][\128-\191]+', ''):find('[\128-\255]'), 'no split character: ' .. etext)
  -- An anchor update reads as its lines and abbreviated sha, without the
  -- lnum/end_lnum it also sets
  local anchored = require('quickfix-review.history').rows({
    { op = 'add', comment = { id = 'x', kind = 'note', filename = '/f', lnum = 5 }, ts = 0 },
    { op = 'update', id = 'x', ts = 0,
      set = { anchor = { sha = 'abcdef123456', lnum = 7, end_lnum = 9, lines = { 'a', 'b', 'c' } },
              lnum = 7, end_lnum = 9 },
      prev = { anchor = { sha = '1234567890ab', lnum = 5, end_lnum = 5, lines = { 'x' } },
               lnum = 5, end_lnum = 5 } },
  }, 'x')
  local text = anchored[2].text
  assert.truthy(text:find('anchor: L5-5 (1234567) -> L7-9 (abcdef1)', 1, true), 'anchor shown: ' .. text)
  assert.falsy(text:find('{', 1, true), 'no inspect braces: ' .. text)
  assert.falsy(text:find('...', 1, true), 'not truncated: ' .. text)
  assert.falsy(text:find('lnum:', 1, true), 'lnum not listed separately: ' .. text)
  -- An anchor with no snapshot says so
  local legacy = require('quickfix-review.history').rows({
    { op = 'update', id = 'y', ts = 0, set = { anchor = { lnum = 3, end_lnum = 4 }, lnum = 3, end_lnum = 4 } },
  }, 'y')
  assert.truthy(legacy[1].text:find('anchor: L3-4 (no snapshot)', 1, true), 'no sha: ' .. legacy[1].text)
  -- A resolver places a logged filename (here one under an old root)
  local record = require('quickfix-review.store.record')
  local resolved = require('quickfix-review.history').rows({
    { op = 'add', comment = { id = 'z', kind = 'note', filename = '/old/a.txt', lnum = 3 }, ts = 0 },
  }, 'z', nil, function(f) return record.resolve_filename(f, '/new', { '/old' }) end)
  assert.equals(resolved[1].where, vim.fn.fnamemodify('/new/a.txt', ':.') .. ':3', 'resolved: ' .. resolved[1].where)
  vim.cmd('ReviewHistory ' .. id) -- prints without error
  qf.clear_review()
end)

assert.run_test('history shows a reply as its author and kind, with its text cut short', function()
  local rows = require('quickfix-review.history').rows({
    { op = 'add', comment = { id = 'x', kind = 'note', filename = '/f', lnum = 1 }, ts = 0 },
    { op = 'reply', id = 'x', author = 'agent', kind = 'reply', text = 'renamed it', ts = 0 },
    { op = 'reply', id = 'x', author = 'user', kind = 'approve', ts = 0 },
    { op = 'reply', id = 'x', author = 'user', kind = 'reply', text = string.rep('long ', 10) .. '\nnext', ts = 0 },
  }, 'x')
  assert.length(rows, 4, 'a row per event')
  assert.equals(rows[2].op, 'reply', 'the op')
  assert.truthy(vim.endswith(rows[2].text, '  agent reply: renamed it'), 'agent reply: ' .. rows[2].text)
  assert.truthy(vim.endswith(rows[3].text, '  user approve'), 'textless approve: ' .. rows[3].text)
  assert.truthy(vim.endswith(rows[4].text, '  user reply: ' .. string.rep('long ', 5) .. 'lo...'),
    'a long text cut to 30 bytes: ' .. rows[4].text)
  assert.falsy(rows[1].text:find('reply', 1, true), 'nothing added to another op: ' .. rows[1].text)
end)

assert.run_test('history without an id is the last 50 events', function()
  local events = {}
  for i = 1, 60 do
    table.insert(events, { op = 'add', comment = { id = 'c' .. i, kind = 'note', filename = '/f', lnum = i }, ts = i })
  end
  local rows = require('quickfix-review.history').rows(events)
  assert.length(rows, 50, 'capped at 50')
  assert.equals(rows[1].id, 'c11', 'the last 50')
  assert.equals(rows[50].id, 'c60', 'newest last')
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  assert.truthy(#qf.history_rows() > 0, 'rows from the log')
  vim.cmd('ReviewHistory')
  qf.clear_review()
end)

assert.run_test(':ReviewHistory warns about an unreadable line once', function()
  reset()
  vim.fn.cursor(1, 1)
  qf.add_comment('ISSUE')
  local fh = io.open(log_file, 'ab')
  fh:write('garbage\n')
  fh:close()
  local calls = capture_notify(function()
    assert.truthy(qf.history_rows(), 'rows')
    assert.truthy(qf.history_rows(), 'rows again')
  end)
  local warns = 0
  for _, c in ipairs(calls) do
    if c.level == vim.log.levels.WARN and c.msg:find('unreadable line', 1, true) then warns = warns + 1 end
  end
  assert.equals(warns, 1, 'warned once: ' .. vim.inspect(calls))
  capture_notify(function() qf.clear_review() end)
end)

-- The texts of a comment's turns as "author:kind:text", in order
local function turn_list(c)
  local store = require('quickfix-review.store')
  return table.concat(vim.tbl_map(function(t)
    return t.author .. ':' .. t.kind .. ':' .. tostring(t.text)
  end, store.turns(c)), ' ')
end

assert.run_test('replies survive a reload from the journal and a restart', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local store = require('quickfix-review.store')
  local id = qf.comments()[1].id
  assert.equals(store.reply(id, 'agent', 'reply', 'first'), 'replied', 'agent reply')
  assert.equals(store.reply(id, 'user', 'approve'), 'replied', 'user approve')
  assert.equals(store.reply(id, 'agent', 'reply', 'second'), 'replied', 'second agent reply')
  local want = 'agent:reply:first user:approve:nil agent:reply:second'
  assert.equals(turn_list(store.get(id)), want, 'the turns, in order')
  assert.length(test_helper.log_ops(test_helper.events_path(), 'reply'), 3, 'one reply event per turn')
  assert.equals(store.get(id).response, nil, 'no response field written')

  assert.equals(store.reload(), true, 'the journal replays')
  assert.equals(turn_list(store.get(id)), want, 'the same after a full replay')

  qf = restart()
  store = require('quickfix-review.store')
  assert.equals(turn_list(store.get(id)), want, 'the same after a restart')
end)

assert.run_test('store.reply: an unknown id or a malformed turn writes nothing', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local store = require('quickfix-review.store')
  local id = qf.comments()[1].id
  assert.equals(store.reply('ffffffffffffffff', 'agent', 'reply', 'x'), 'missing', 'unknown id')
  assert.equals(store.reply(id, 'agent', 'approve'), nil, 'an agent cannot approve')
  assert.equals(store.reply(id, 'agent', 'reply', ''), nil, 'empty text refused')
  assert.equals(store.reply(id, 'agent', 'reply', nil), nil, 'nil text refused')
  assert.equals(store.reply(id, 'robot', 'reply', 'x'), nil, 'unknown author refused')
  assert.length(test_helper.log_ops(test_helper.events_path(), 'reply'), 0, 'no reply logged')
  assert.equals(turn_list(store.get(id)), '', 'no turn')
end)

assert.run_test('replies survive delete then restore', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local store = require('quickfix-review.store')
  local id = qf.comments()[1].id
  assert.equals(store.reply(id, 'agent', 'reply', 'kept'), 'replied', 'replied')
  assert.equals(store.remove(id), 1, 'deleted')
  assert.equals(store.get(id), nil, 'gone')
  assert.equals(store.reply(id, 'agent', 'reply', 'late'), 'missing', 'no reply to a deleted comment')
  qf.restore_comment()
  assert.equals(turn_list(store.get(id)), 'agent:reply:kept', 'the reply came back with it')
  assert.equals(store.reload(), true, 'the journal replays')
  assert.equals(turn_list(store.get(id)), 'agent:reply:kept', 'and after a full replay')
end)

assert.run_test('two replies to one comment in different segments both show, in file order', function()
  reset()
  vim.fn.cursor(2, 1)
  qf.add_comment('ISSUE')
  local store = require('quickfix-review.store')
  local id = qf.comments()[1].id
  -- Every write seals the segment it lands in, so each reply gets its own
  -- file (as two branches that each sealed and replied would leave them)
  require('quickfix-review.config').options.segment_max_bytes = 1
  assert.equals(store.reply(id, 'agent', 'reply', 'from one branch'), 'replied', 'first reply')
  assert.equals(store.reply(id, 'agent', 'reply', 'from the other'), 'replied', 'second reply')
  local where = {}
  for _, s in ipairs(test_helper.segments_of(test_helper.events_path())) do
    for _, ev in ipairs(test_helper.log_ops(s.path, 'reply')) do table.insert(where, s.n .. ':' .. ev.text) end
  end
  assert.length(where, 2, 'two reply events: ' .. vim.inspect(where))
  assert.truthy(where[1]:match('^%d+') ~= where[2]:match('^%d+'), 'in different segments: ' .. vim.inspect(where))
  assert.equals(where[1]:match(':(.*)$'), 'from one branch', 'file order')

  qf = restart()
  store = require('quickfix-review.store')
  assert.equals(store.reload(), true, 'the journal replays')
  assert.equals(turn_list(store.get(id)), 'agent:reply:from one branch agent:reply:from the other',
    'both replies, in file order')
  assert.equals(store.last_agent_text(store.get(id)), 'from the other', 'the newest is the later file\'s')
end)

-- The lines of the one float open now
local function float_lines()
  local open = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then table.insert(open, win) end
  end
  assert.length(open, 1, 'floating windows open')
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(open[1]), 0, -1, false)
end

assert.run_test('the float and the markdown export show every turn, in order', function()
  reset()
  vim.cmd('edit ' .. test_file)
  vim.fn.cursor(2, 1)
  qf.add_comment('NOTE')
  local store = require('quickfix-review.store')
  local id = qf.comments()[1].id
  assert.equals(store.reply(id, 'agent', 'reply', 'first answer'), 'replied', 'agent reply')
  assert.equals(store.reply(id, 'user', 'reply', 'why not both'), 'replied', 'user reply')
  assert.equals(store.reply(id, 'user', 'approve', 'looks right'), 'replied', 'user approve')
  assert.equals(store.reply(id, 'user', 'unapprove'), 'replied', 'user unapprove')
  local want = { 'Agent: first answer', 'You: why not both', 'You: approved: looks right', 'You: approval withdrawn' }

  local ok, err = pcall(function()
    vim.fn.cursor(2, 1)
    qf.view_comment()
    local lines = float_lines()
    local turns = vim.tbl_filter(function(l)
      return vim.startswith(l, 'Agent: ') or vim.startswith(l, 'You: ')
    end, lines)
    assert.equals(table.concat(turns, '|'), table.concat(want, '|'),
      'the four turn lines, in order: ' .. vim.inspect(lines))
    assert.falsy(table.concat(lines, '\n'):find('Response:', 1, true), 'no Response: label')
    assert.falsy(table.concat(lines, '\n'):find('\n\n\n', 1, true), 'one blank line between turns')
  end)
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  if not ok then error(err, 0) end

  local md = export_markdown()
  assert.truthy(md:find(' | ' .. table.concat(want, ' | ') .. '\n', 1, true), 'four | parts, in order: ' .. md)
  assert.falsy(md:find('Response:', 1, true), 'no Response: label in the markdown: ' .. md)

  -- A textless approve, then a later answer: the picker row shows the
  -- newest agent text only
  assert.equals(store.reply(id, 'agent', 'reply', 'second answer\nits second line'), 'replied', 'agent reply')
  assert.equals(store.reply(id, 'user', 'approve'), 'replied', 'textless approve')
  assert.truthy(export_markdown():find(' | You: approved\n', 1, true), 'a textless approve ends at approved')
  assert.equals(store.reply(id, 'agent', 'reply', 'third answer\nits second line'), 'replied', 'agent reply')
  local text = test_helper.picker_rows()[1].text
  assert.truthy(text:find(' | Response: third answer', 1, true), 'the picker row shows the newest answer: ' .. text)
  assert.falsy(text:find('first answer', 1, true), 'not the first: ' .. text)
  assert.falsy(text:find('its second line', 1, true), 'only its first line: ' .. text)
  assert.falsy(text:find('looks right', 1, true), 'nothing for the user turn: ' .. text)
end)

assert.run_test('normalize keeps well-formed replies only, in order, and never in extra', function()
  local record = require('quickfix-review.store.record')
  local good1 = { eid = 'e1', ts = 1, author = 'agent', kind = 'reply', text = 'one' }
  local good2 = { eid = 'e2', ts = 2, author = 'user', kind = 'approve' }
  local item = { id = 'aaaaaaaaaaaaaaaa', filename = '/f.txt', lnum = 1, kind = 'note', body = 'b', created_at = 1,
    replies = {
      good1,
      { eid = 'e3', ts = 3, author = 'agent', kind = 'approve' },
      'not a turn',
      { eid = 'e4', ts = 1 / 0, author = 'agent', kind = 'reply', text = 'inf ts' },
      { ts = 5, author = 'agent', kind = 'reply', text = 'no eid' },
      good2,
    } }
  local calls = capture_notify(function()
    local c = record.normalize(item)
    assert.truthy(vim.deep_equal(c.replies, { good1, good2 }), 'the well-formed turns: ' .. vim.inspect(c.replies))
    assert.truthy(c.replies ~= item.replies, 'a new list')
    assert.equals(c.extra, nil, 'replies is not an extra field')
  end)
  assert.length(calls, 0, 'no warning')
  assert.length(item.replies, 6, 'the record given is not changed')
  item.replies = { 'junk' }
  assert.equals(record.normalize(item).replies, nil, 'no replies field when none is well-formed')
  item.replies = nil
  assert.equals(record.normalize(item).replies, nil, 'nor when there are none')
end)

-- Final cleanup
test_helper.cleanup_test_environment()

return assert
