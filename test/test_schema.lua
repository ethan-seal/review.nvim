-- Tests for the storage schema: version 2 records as logged in add events
-- (written by this or an older version, or by another tool), and how they
-- load
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning schema tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file('line 1\nline 2\nline 3\nline 4\nline 5\n')
local abs = vim.fn.fnamemodify(test_file, ':p')

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  assert.truthy(fh, 'can open ' .. path)
  local content = fh:read('*a')
  fh:close()
  return content
end

-- The live records in the event log of the review at `path`
local function logged(path)
  return test_helper.saved(test_helper.events_path(path))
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

local function warnings(calls)
  local found = {}
  for _, c in ipairs(calls) do
    if c.level == vim.log.levels.WARN then table.insert(found, c) end
  end
  return found
end

-- Simulate quitting and reopening Neovim on `path`
local function restart(path)
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  local fresh = require('quickfix-review')
  fresh.setup({ storage_file = path or test_helper.storage_file })
  return fresh
end

-- A fresh storage path in its own directory
local function fresh_path()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  return dir .. '/review.json', dir
end

-- Run fn against a review whose journal holds an add event of each of
-- `records` (Lua tables encoded as JSON, or raw JSON strings); cleans up
-- afterwards
local function with_records(records, fn)
  local path, dir = fresh_path()
  local lines = {}
  for i, r in ipairs(records) do lines[i] = test_helper.add_line(r, i) end
  test_helper.seed_journal(lines, path)
  local ok, err = pcall(fn, path)
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end

local EXPORT_CONFIG = { export = { header = '# Review', type_legend = 'Types: ISSUE' } }

local function export(comments)
  local md, err = require('quickfix-review.export').to_markdown(comments, EXPORT_CONFIG)
  assert.truthy(md, 'export succeeds: ' .. tostring(err))
  return md
end

assert.run_test('issue and insight keep distinct kinds through save and load', function()
  local path, dir = fresh_path()
  local ok, err = pcall(function()
    qf = restart(path)
    vim.fn.cursor(1, 1)
    qf.add_comment('ISSUE')
    vim.fn.cursor(2, 1)
    qf.add_comment('INSIGHT')

    qf = restart(path)
    local list = qf.comments()
    assert.equals(list[1].kind, 'issue', 'issue in memory')
    assert.equals(list[2].kind, 'insight', 'insight in memory')
    local on_disk = logged(path)
    assert.equals(on_disk[1].kind, 'issue', 'issue on disk')
    assert.equals(on_disk[2].kind, 'insight', 'insight on disk')

    local counts = {}
    for _, entry in ipairs(qf.summary_data().by_type) do counts[entry[1]] = entry[2] end
    assert.equals(counts.issue, 1, 'one issue counted')
    assert.equals(counts.insight, 1, 'one insight counted')
  end)
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- The lines of the float view_comment opens on line `lnum` of the test file,
-- which it then closes
local function float_lines(lnum)
  vim.cmd('edit ' .. test_file)
  vim.fn.cursor(lnum, 1)
  local wins_before = {}
  for _, w in ipairs(vim.api.nvim_list_wins()) do wins_before[w] = true end
  qf.view_comment()
  local float
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if not wins_before[w] and vim.api.nvim_win_get_config(w).relative ~= '' then float = w end
  end
  assert.truthy(float, 'float opened')
  local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(float), 0, -1, false)
  -- Close it the way moving the cursor does, so its close autocmds go too
  vim.api.nvim_exec_autocmds('CursorMoved', {})
  assert.falsy(vim.api.nvim_win_is_valid(float), 'float closed')
  return lines
end

-- An issue on line 2 and a suggestion on lines 3-5 with a response
local VIEWED = {
  { id = '00000000000000a1', filename = abs, lnum = 2, end_lnum = 2, kind = 'issue', body = 'off by one',
    created_at = 1700000000 },
  { id = '00000000000000a2', filename = abs, lnum = 3, end_lnum = 5, kind = 'suggestion', body = 'extract this',
    response = 'done in abc123', created_at = 1700000000 },
}

assert.run_test('view_comment shows the response on its own line', function()
  with_records(VIEWED, function(path)
    qf = restart(path)
    local lines = float_lines(3)
    assert.equals(lines[1], '[SUGGESTION:L3-5] extract this', 'headline without the response')
    assert.equals(lines[2], '', 'blank separator')
    assert.equals(lines[3], 'Agent: done in abc123', 'response line')
  end)
end)

assert.run_test('view_comment shows no response line for a comment without one', function()
  with_records(VIEWED, function(path)
    qf = restart(path)
    local lines = float_lines(2)
    assert.equals(lines[1], '[ISSUE] off by one', 'headline')
    assert.falsy(table.concat(lines, '\n'):find('Agent:', 1, true), 'no response line')
    assert.length(lines, 1, 'the headline alone')
  end)
end)

assert.run_test('a legacy text field in a logged record is merged', function()
  with_records({ {
    id = '00000000000000b1', filename = abs, lnum = 1, end_lnum = 2, kind = 'issue', body = 'foo',
    created_at = 1700000000, text = '[ISSUE:L1-2] foo | Response: fixed',
  } }, function(path)
    qf = restart(path)
    local list = qf.comments()
    assert.length(list, 1, 'loaded')
    assert.equals(list[1].response, 'fixed', 'response taken from text')
    assert.equals(list[1].body, 'foo', 'body kept')
    assert.equals(list[1].extra, nil, 'text is not an extra')
    assert.truthy(export(list):find(' | Agent: fixed', 1, true), 'export shows the response')

    local bytes = read_bytes(test_helper.segment_path(1, path))
    qf = restart(path)
    assert.equals(qf.comments()[1].response, 'fixed', 'response after restart')
    assert.equals(read_bytes(test_helper.segment_path(1, path)), bytes, 'nothing logged by loading')
  end)

  -- Text without a headline keeps the record's kind and body
  with_records({ {
    id = '00000000000000b2', filename = abs, lnum = 1, end_lnum = 1, kind = 'issue', body = 'b',
    created_at = 1700000000, text = ' | Response: x',
  } }, function(path)
    qf = restart(path)
    local c = qf.comments()[1]
    assert.equals(c.kind, 'issue', 'kind kept')
    assert.equals(c.body, 'b', 'body kept')
    assert.equals(c.response, 'x', 'response from headline-less text')
  end)

  -- A response in the text replaces the record's
  with_records({ {
    id = '00000000000000b3', filename = abs, lnum = 1, end_lnum = 1, kind = 'note', body = 'b',
    response = 'old', created_at = 1700000000, text = '[NOTE] b | Response: new',
  } }, function(path)
    qf = restart(path)
    assert.equals(qf.comments()[1].response, 'new', 'text response wins')
  end)

  -- A record with only text gets its kind and body from it
  with_records({ {
    id = '00000000000000b4', filename = abs, lnum = 1, end_lnum = 1, created_at = 1700000000,
    text = '[ISSUE] bar',
  } }, function(path)
    qf = restart(path)
    local c = qf.comments()[1]
    assert.equals(c.kind, 'issue', 'kind from text')
    assert.equals(c.body, 'bar', 'body from text')
    assert.equals(c.response, nil, 'no response')
  end)
end)

assert.run_test('an unknown record field survives load and save', function()
  with_records({ {
    id = '00000000000000c1', filename = abs, lnum = 1, end_lnum = 1, kind = 'note', body = 'a',
    created_at = 1700000000, foo = 1,
  } }, function(path)
    qf = restart(path)
    assert.equals(qf.comments()[1].extra.foo, 1, 'kept in memory as an extra')

    vim.cmd('edit ' .. test_file)
    vim.fn.cursor(2, 1)
    qf.add_comment('NOTE')
    local on_disk = logged(path)
    assert.length(on_disk, 2, 'saved')
    assert.equals(on_disk[1].foo, 1, 'logged at the top level')
    assert.equals(on_disk[1].extra, nil, 'no extra key on disk')
    assert.equals(on_disk[2].extra, nil, 'no extra key on a new comment')
    assert.equals(qf.comments()[2].extra, nil, 'an anchor is not an extra')
    assert.truthy(type(qf.comments()[2].anchor) == 'table', 'the new comment has an anchor')
    assert.truthy(type(on_disk[2].anchor) == 'table', 'the anchor is logged')

    qf = restart(path)
    assert.equals(qf.comments()[1].extra.foo, 1, 'an extra again after restart')
    vim.fn.cursor(3, 1)
    qf.add_comment('NOTE')
    on_disk = logged(path)
    assert.length(on_disk, 3, 'saved again')
    assert.equals(on_disk[1].foo, 1, 'still at the top level')
    assert.equals(on_disk[1].extra, nil, 'still no extra key')
  end)
end)

assert.run_test('a logged record with a bad lnum is not shown; numeric strings are coerced', function()
  with_records({
    { id = '00000000000000d1', filename = abs, lnum = 'x', end_lnum = 1, kind = 'note', body = 'bad',
      created_at = 1700000000 },
    { id = '00000000000000d2', filename = abs, lnum = '12', end_lnum = '13', kind = 'issue', body = 'str',
      created_at = 1700000000 },
    { id = '00000000000000d3', filename = abs, lnum = 2, end_lnum = 2, kind = 'note', body = 'ok',
      created_at = 1700000000 },
  }, function(path)
    qf = restart(path)
    local list = qf.comments()
    assert.length(list, 2, 'the other records load')
    assert.equals(list[1].lnum, 12, 'numeric string lnum coerced')
    assert.equals(list[1].end_lnum, 13, 'numeric string end_lnum coerced')

    qf.show_list()
    assert.length(vim.fn.getqflist(), 2, 'quickfix view built')
    vim.fn.setqflist({}, 'f')
    assert.truthy(export(list), 'export works')

    local bytes = read_bytes(test_helper.segment_path(1, path))
    qf = restart(path)
    assert.length(qf.comments(), 2, 'reloads')
    assert.equals(read_bytes(test_helper.segment_path(1, path)), bytes, 'nothing logged by loading')
  end)
end)

assert.run_test('a non-finite lnum is not shown, not a save failure', function()
  -- Raw JSON: vim.json.encode refuses inf, but a log line may hold it
  local f = vim.json.encode(abs)
  with_records({
    '{"id":"00000000000000f1","filename":' .. f
      .. ',"lnum":"1e999","end_lnum":1,"kind":"note","body":"str inf","created_at":1700000000}',
    '{"id":"00000000000000f2","filename":' .. f
      .. ',"lnum":1e999,"end_lnum":1,"kind":"note","body":"num inf","created_at":1700000000}',
    '{"id":"00000000000000f3","filename":' .. f
      .. ',"lnum":2,"end_lnum":1e999,"kind":"note","body":"ok","created_at":1e999,'
      .. '"anchor":{"lnum":"1e999","end_lnum":2}}',
    '{"id":"00000000000000f4","filename":' .. f
      .. ',"lnum":3,"end_lnum":3,"kind":"note","body":"anchored","created_at":1700000000,'
      .. '"anchor":{"lnum":3,"end_lnum":"1e999"}}',
  }, function(path)
    qf = restart(path)
    local list = qf.comments()
    assert.length(list, 2, 'the finite records load')
    assert.equals(list[1].end_lnum, 2, 'inf end_lnum treated as unset')
    assert.truthy(list[1].created_at ~= math.huge, 'inf created_at replaced')
    assert.equals(list[1].anchor.sha, nil, 'inf anchor lnum: no logged anchor')
    assert.equals(list[2].anchor.end_lnum, 3, 'inf anchor end_lnum treated as unset')

    -- A save after load works (encode would fail on inf)
    vim.cmd('edit ' .. test_file)
    vim.fn.cursor(4, 1)
    qf.add_comment('NOTE')
    assert.length(qf.comments(), 3, 'saved')

    -- An add with an inf lnum is refused, not logged
    local store = require('quickfix-review.store')
    local bytes = read_bytes(test_helper.segment_path(1, path))
    assert.equals(store.add({ filename = abs, lnum = '1e999', kind = 'note', body = 'x' }), false, 'add refused')
    assert.equals(read_bytes(test_helper.segment_path(1, path)), bytes, 'nothing logged')

    qf = restart(path)
    assert.length(qf.comments(), 3, 'reloads')
  end)
end)

assert.run_test('a non-finite number in an unknown field or in context is dropped with a warning', function()
  with_records({
    '{"id":"00000000000000f5","filename":' .. vim.json.encode(abs)
      .. ',"lnum":2,"end_lnum":2,"kind":"note","body":"weird","created_at":1700000000,'
      .. '"weird":1e999,"keep":[1,1e999,2],"context":{"x":1e999,"y":"kept"}}',
  }, function(path)
    local list
    local calls = capture_notify(function()
      qf = restart(path)
      list = qf.comments()
    end)
    assert.length(list, 1, 'the record loads')
    local warns = warnings(calls)
    assert.length(warns, 1, 'one warning: ' .. vim.inspect(warns))
    assert.truthy(warns[1].msg:find('00000000000000f5', 1, true), 'names the record: ' .. warns[1].msg)
    assert.equals(list[1].extra.weird, nil, 'inf field dropped')
    assert.truthy(vim.deep_equal(list[1].extra.keep, { 1, 2 }),
      'list kept without a hole: ' .. vim.inspect(list[1].extra.keep))
    assert.equals(list[1].context.x, nil, 'inf context value dropped')
    assert.equals(list[1].context.y, 'kept', 'the rest of context kept')

    vim.cmd('edit ' .. test_file)
    vim.fn.cursor(4, 1)
    qf.add_comment('NOTE')
    assert.length(qf.comments(), 2, 'a later add still logs')
  end)
end)

assert.run_test('legacy text the record did not take is kept as extra.legacy_text', function()
  with_records({
    { id = '00000000000000a1', filename = abs, lnum = 1, end_lnum = 1, kind = 'issue', body = 'a',
      created_at = 1700000000, text = '[ISSUE:L1] b' },
    { id = '00000000000000a2', filename = abs, lnum = 2, end_lnum = 2, kind = 'note', body = 'a',
      created_at = 1700000000, text = '[NOTE] a | response: lower' },
    { id = '00000000000000a3', filename = abs, lnum = 3, end_lnum = 3, kind = 'note', body = 'same',
      created_at = 1700000000, text = '[ISSUE] same' },
    { id = '00000000000000a4', filename = abs, lnum = 4, end_lnum = 4, kind = 'issue', body = 'c',
      created_at = 1700000000, text = '[ISSUE:L4] c | Response: done' },
  }, function(path)
    qf = restart(path)
    local list = qf.comments()
    assert.length(list, 4, 'loaded')
    assert.equals(list[1].body, 'a', 'record body kept')
    assert.equals(list[1].extra.legacy_text, '[ISSUE:L1] b', 'differing body: text kept')
    assert.equals(list[2].extra.legacy_text, '[NOTE] a | response: lower', 'lowercase response: text kept')
    assert.equals(list[3].kind, 'note', 'record kind kept')
    assert.equals(list[3].extra.legacy_text, '[ISSUE] same', 'differing kind: text kept')
    assert.equals(list[4].extra, nil, 'fully taken text is dropped')
    assert.equals(list[4].response, 'done', 'response merged')

    -- Survives a later add event and a replay of the log
    vim.cmd('edit ' .. test_file)
    vim.fn.cursor(5, 1)
    qf.add_comment('NOTE')
    require('quickfix-review.store').reload()
    assert.equals(qf.comments()[1].extra.legacy_text, '[ISSUE:L1] b', 'after reload')
    qf = restart(path)
    assert.equals(qf.comments()[1].extra.legacy_text, '[ISSUE:L1] b', 'after restart')
    assert.equals(qf.comments()[2].extra.legacy_text, '[NOTE] a | response: lower', 'second after restart')
  end)

  -- An add event carrying unconsumed text keeps it too
  local path, dir = fresh_path()
  local ok, err = pcall(function()
    qf = restart(path)
    local store = require('quickfix-review.store')
    assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'issue', body = 'a', text = '[ISSUE:L1] b' }), 'added')
    assert.equals(logged(path)[1].legacy_text, '[ISSUE:L1] b', 'logged')
    store.reload()
    assert.equals(store.all()[1].extra.legacy_text, '[ISSUE:L1] b', 'replayed')
  end)
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

assert.run_test('a logged add event without an anchor is shown at its line after a restart', function()
  local path, dir = fresh_path()
  local ok, err = pcall(function()
    qf = restart(path)
    -- As a version before anchors logged it
    assert.truthy(require('quickfix-review.store').add({
      id = '00000000000000e1', filename = abs, lnum = 3, end_lnum = 4,
      kind = 'issue', body = 'legacy', created_at = 1700000000,
    }), 'added')
    assert.equals(logged(path)[1].anchor, nil, 'logged without an anchor')

    qf = restart(path)
    local c = qf.comments()[1]
    assert.equals(c.anchor.sha, nil, 'no sha')
    assert.equals(c.anchor.lnum, 3, 'anchor lnum')
    assert.equals(c.anchor.end_lnum, 4, 'anchor end_lnum')
    assert.equals(c.pos.lnum, 3, 'pos lnum')
    assert.equals(c.pos.end_lnum, 4, 'pos end_lnum')
    qf.show_list()
    local rows = vim.fn.getqflist()
    assert.equals(rows[1].lnum, 3, 'qf row at its line')
    assert.equals(rows[1].end_lnum, 4, 'qf row end')
    vim.fn.setqflist({}, 'f')
    local on_disk = logged(path)[1]
    assert.equals(on_disk.anchor, nil, 'still no anchor logged')
    assert.equals(on_disk.pos, nil, 'no pos logged')
  end)
  qf = restart()
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- Final cleanup
test_helper.cleanup_test_environment()

return assert
