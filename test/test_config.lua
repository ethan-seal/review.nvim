-- Tests for configuration: comment_types validation, the export legend and
-- the order comment types are listed in
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local config = require('quickfix-review.config')
local utils = require('quickfix-review.utils')

print('\nRunning config tests...')

test_helper.setup_test_environment()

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

for _, case in ipairs({ { 'an empty table', {} }, { 'a string', 'x' } }) do
  assert.run_test('comment_types as ' .. case[1] .. ' falls back to the defaults with a warning', function()
    local calls = capture_notify(function()
      config.setup({ storage_file = test_helper.storage_file, comment_types = case[2] })
    end)
    assert.length(warnings(calls), 1, 'one warning')
    assert.matches(warnings(calls)[1].msg, 'comment_types', 'warning names the option')
    assert.truthy(utils.get_comment_type_config('issue'), 'issue type available')
    assert.equals(vim.tbl_count(config.options.comment_types), 6, 'all default types')
  end)
end

assert.run_test('a valid comment_types gives no warning', function()
  local calls = capture_notify(function()
    config.setup({ storage_file = test_helper.storage_file, comment_types = { bug = { sign = 'B', description = 'Bugs' } } })
  end)
  assert.length(warnings(calls), 0, 'no warning')
  assert.equals(vim.tbl_count(config.options.comment_types), 1, 'user types replace the defaults')
end)

assert.run_test('type_legend is generated when not set, in type order', function()
  config.setup({ storage_file = test_helper.storage_file })
  assert.equals(config.options.export.type_legend,
    'Comment types: ISSUE (Problems to fix), SUGGESTION (Improvements), NOTE (Observations), '
      .. 'PRAISE (Positive feedback), QUESTION (Clarification needed), INSIGHT (Useful observations)\n',
    'generated legend')
end)

assert.run_test('a user type_legend is kept, even an empty one', function()
  config.setup({ storage_file = test_helper.storage_file, export = { type_legend = 'X\n' } })
  assert.equals(config.options.export.type_legend, 'X\n', 'custom legend kept')
  config.setup({ storage_file = test_helper.storage_file, export = { type_legend = '' } })
  assert.equals(config.options.export.type_legend, '', 'empty legend kept')
  assert.equals(config.options.export.header, config.defaults.export.header, 'other export options default')
end)

assert.run_test('get_comment_types lists defaults in order, then extra types sorted', function()
  config.setup({
    storage_file = test_helper.storage_file,
    additional_comment_types = {
      zeta = { sign = 'Z', description = 'z' },
      alpha = { sign = 'A', description = 'a' },
    },
  })
  local expected = { 'issue', 'suggestion', 'note', 'praise', 'question', 'insight', 'alpha', 'zeta' }
  for _ = 1, 3 do
    assert.equals(table.concat(utils.get_comment_types(), ','), table.concat(expected, ','), 'order')
  end
end)

assert.run_test('options hold the defaults before setup()', function()
  package.loaded['quickfix-review.config'] = nil
  local fresh = require('quickfix-review.config')
  package.loaded['quickfix-review.config'] = config
  assert.equals(vim.tbl_count(fresh.options.comment_types), 6, 'default comment types')
  assert.truthy(fresh.options.signs.issue, 'signs derived')
  assert.matches(fresh.options.export.type_legend, '^Comment types: ISSUE', 'legend derived')
  assert.equals(fresh.options.keymaps.add_issue, '<leader>ci', 'type keymaps derived')
  assert.equals(fresh.options.keymaps.edit, '<leader>cm', 'edit keymap')
  assert.equals(fresh.options.keymaps.approve, '<leader>cA', 'approve keymap')
  local lhs_of = {}
  for name, lhs in pairs(fresh.options.keymaps) do
    if lhs then
      assert.equals(lhs_of[lhs], nil, 'default keymaps ' .. tostring(lhs_of[lhs]) .. ' and ' .. name .. ' share ' .. lhs)
      lhs_of[lhs] = name
    end
  end
  assert.equals(fresh.options.storage_file, nil, 'no storage_file by default')
  assert.equals(fresh.options.storage_dir, nil, 'default storage_dir')
  assert.equals(fresh.options.auto_show, nil, 'no auto_show option')
  assert.equals(fresh.options.segment_max_bytes, 4 * 1024 * 1024, 'seal segments at 4 MiB')
  assert.equals(fresh.options.checkpoint_every, nil, 'no checkpoint interval')
  assert.equals(fresh.options.checkpoint_keep, nil, 'no checkpoint count')
  assert.equals(fresh.options.log_max_bytes, nil, 'no v2 rotation option')
  assert.equals(fresh.options.log_retention_days, nil, 'no retention option')
end)

assert.run_test('a bad segment_max_bytes falls back with a warning; a good one is kept; v2 ones are deprecated', function()
  local calls = capture_notify(function()
    config.setup({ storage_file = test_helper.storage_file, segment_max_bytes = 0 })
  end)
  assert.length(warnings(calls), 1, 'one warning')
  assert.equals(config.options.segment_max_bytes, 4 * 1024 * 1024, 'default size')
  calls = capture_notify(function()
    config.setup({ storage_file = test_helper.storage_file, segment_max_bytes = 1000 })
  end)
  assert.length(warnings(calls), 0, 'no warning')
  assert.equals(config.options.segment_max_bytes, 1000, 'size kept')
  local notify = require('quickfix-review.notify')
  notify.forget('deprecated-log_max_bytes')
  notify.forget('deprecated-log_retention_days')
  calls = capture_notify(function()
    config.setup({ storage_file = test_helper.storage_file, log_max_bytes = 2000, log_retention_days = 30 })
  end)
  assert.length(warnings(calls), 2, 'each v2 option noted')
  assert.equals(config.options.segment_max_bytes, 2000, 'log_max_bytes is segment_max_bytes')
  assert.equals(config.options.log_retention_days, nil, 'retention ignored')
  config.setup({ storage_file = test_helper.storage_file })
end)

assert.run_test('checkpoint_every and checkpoint_keep are ignored, each noted once', function()
  local notify = require('quickfix-review.notify')
  notify.forget('deprecated-checkpoint_every')
  notify.forget('deprecated-checkpoint_keep')
  local calls = capture_notify(function()
    config.setup({ storage_file = test_helper.storage_file, checkpoint_every = 10, checkpoint_keep = 3 })
  end)
  local msgs = vim.tbl_map(function(c) return c.msg end, warnings(calls))
  table.sort(msgs)
  assert.equals(vim.inspect(msgs), vim.inspect({
    'quickfix-review: checkpoint_every is ignored: the review no longer keeps checkpoints',
    'quickfix-review: checkpoint_keep is ignored: the review no longer keeps checkpoints',
  }), 'one WARN each')
  assert.equals(config.options.checkpoint_every, nil, 'checkpoint_every dropped')
  assert.equals(config.options.checkpoint_keep, nil, 'checkpoint_keep dropped')
  calls = capture_notify(function()
    config.setup({ storage_file = test_helper.storage_file, checkpoint_every = 10, checkpoint_keep = 3 })
  end)
  assert.length(warnings(calls), 0, 'a second setup warns no more')
  config.setup({ storage_file = test_helper.storage_file })
end)

for _, value in ipairs({ true, false }) do
  assert.run_test('auto_show = ' .. tostring(value) .. ' is ignored with one warning across setups', function()
    local notify = require('quickfix-review.notify')
    -- As in a fresh Neovim
    notify.forget('deprecated-auto_show')
    local calls = capture_notify(function()
      config.setup({ storage_file = test_helper.storage_file, auto_show = value })
    end)
    local w = warnings(calls)
    assert.length(w, 1, 'one warning')
    assert.equals(w[1].msg, 'quickfix-review: auto_show is ignored: the review is no longer a quickfix list',
      'the warning')
    assert.equals(w[1].level, vim.log.levels.WARN, 'at WARN')
    assert.equals(config.options.auto_show, nil, 'auto_show dropped')
    calls = capture_notify(function()
      config.setup({ storage_file = test_helper.storage_file, auto_show = value })
    end)
    assert.length(warnings(calls), 0, 'a second setup warns no more')
    config.setup({ storage_file = test_helper.storage_file })
  end)
end

assert.run_test('a comment type sign wider than 2 cells warns and is truncated', function()
  local ok, err = pcall(function()
    local calls = capture_notify(function()
      config.setup({ storage_file = test_helper.storage_file,
        additional_comment_types = { nit = { sign = 'NIT', highlight = 'DiagnosticHint', description = 'Nits' } } })
    end)
    local warned = warnings(calls)
    assert.length(warned, 1, 'warned once')
    assert.truthy(warned[1].msg:find("'NIT'", 1, true), 'names the sign: ' .. warned[1].msg)
    assert.truthy(warned[1].msg:find('nit', 1, true), 'names the key: ' .. warned[1].msg)
    assert.equals(config.options.signs.nit.text, 'NI', 'truncated to 2 cells')
    assert.equals(config.options.signs.issue.text, config.options.comment_types.issue.sign, 'other signs untouched')
  end)
  test_helper.setup_test_environment()
  if not ok then error(err, 0) end
end)

assert.run_test('a user signs table with a wide sign warns and is truncated, not mutated', function()
  local ok, err = pcall(function()
    local user_signs = { note = { text = 'NIT', texthl = 'DiagnosticInfo' }, issue = { text = '!', texthl = 'DiagnosticError' } }
    local calls = capture_notify(function()
      config.setup({ storage_file = test_helper.storage_file, signs = user_signs })
    end)
    local warned = warnings(calls)
    assert.length(warned, 1, 'warned once')
    assert.truthy(warned[1].msg:find("'NIT'", 1, true), 'names the sign: ' .. warned[1].msg)
    assert.truthy(vim.fn.strdisplaywidth(config.options.signs.note.text) <= 2, 'fits 2 cells')
    assert.equals(config.options.signs.note.texthl, 'DiagnosticInfo', 'other fields kept')
    assert.equals(user_signs.note.text, 'NIT', "user's table not mutated")
  end)
  test_helper.setup_test_environment()
  if not ok then error(err, 0) end
end)

assert.run_test('wide multibyte signs are truncated by display width', function()
  local ok, err = pcall(function()
    capture_notify(function()
      config.setup({ storage_file = test_helper.storage_file,
        signs = { note = { text = '💬💬', texthl = 'X' }, issue = { text = '🔥', texthl = 'X' } } })
    end)
    assert.equals(config.options.signs.note.text, '💬', 'keeps whole wide characters')
    assert.equals(config.options.signs.issue.text, '🔥', 'a 2-cell emoji is kept')
  end)
  test_helper.setup_test_environment()
  if not ok then error(err, 0) end
end)

-- Put the test configuration back for the files that run after this one
test_helper.setup_test_environment()
test_helper.cleanup_test_environment()

return assert
