-- Tests that the directories a review is made of are fsynced into their
-- parents when the plugin creates them
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning durability tests...')

local qf = test_helper.setup_test_environment()
local original_cwd = vim.fn.getcwd(-1, -1)

assert.run_test('ensure_dir fsyncs the parent of each directory it creates', function()
  local file = require('quickfix-review.file')
  local segment = require('quickfix-review.store.segment')

  local made = vim.fn.tempname() .. '-ensure'
  vim.fn.mkdir(made, 'p')
  local root = vim.uv.fs_realpath(made)

  -- file.disk, recording the directories made and the directories fsynced
  local calls, paths = {}, {}
  local fs = setmetatable({
    mkdirp = function(path, mode)
      table.insert(calls, 'mkdirp ' .. path)
      return file.disk.mkdirp(path, mode)
    end,
    open = function(path, flags, mode)
      local fd, err, name = file.disk.open(path, flags, mode)
      if fd then paths[fd] = path end
      return fd, err, name
    end,
    fsync = function(fd)
      table.insert(calls, 'fsync ' .. tostring(paths[fd]))
      return file.disk.fsync(fd)
    end,
  }, { __index = file.disk })

  local ok = segment.ensure_dir(root .. '/a/b/c', fs)
  assert.truthy(ok, 'made a/b/c')
  assert.truthy(vim.fn.isdirectory(root .. '/a/b/c') == 1, 'a/b/c is a directory')
  assert.equals(table.concat(calls, '\n'), table.concat({
    'mkdirp ' .. root .. '/a/b/c',
    'fsync ' .. root,
    'fsync ' .. root .. '/a',
    'fsync ' .. root .. '/a/b',
  }, '\n'), 'the mkdirs, then the fsyncs of the root, a and b')

  calls = {}
  assert.truthy(segment.ensure_dir(root .. '/a/b/c', fs), 'an existing directory')
  assert.equals(#calls, 0, 'an existing directory costs no mkdir and no fsync')

  calls = {}
  assert.truthy(segment.ensure_dir(root .. '/a/b/d', fs), 'a new directory in an existing one')
  assert.equals(table.concat(calls, '\n'), 'mkdirp ' .. root .. '/a/b/d\nfsync ' .. root .. '/a/b', 'only its parent')
end)

assert.run_test('a first anchored add fsyncs the repo root once .quickfix-review exists', function()
  local dir = vim.fn.tempname() .. '-durable'
  vim.fn.mkdir(dir, 'p')
  local r = vim.system({ 'git', '-C', dir, 'init', '-q' }, {
    text = true, env = { GIT_CONFIG_GLOBAL = '/dev/null', GIT_CONFIG_NOSYSTEM = '1' },
  }):wait()
  assert.equals(r.code, 0, 'git init: ' .. tostring(r.stderr))
  local root = vim.uv.fs_realpath(dir)
  local path = root .. '/durable.txt'
  vim.fn.writefile({ 'line 1', 'line 2', 'line 3' }, path)

  local data = vim.fn.tempname() .. '-data'
  vim.fn.mkdir(data, 'p')
  local original_data_home = vim.env.XDG_DATA_HOME
  vim.env.XDG_DATA_HOME = data
  vim.cmd('cd ' .. vim.fn.fnameescape(root))
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  qf = require('quickfix-review')
  qf.setup({ keymaps = { add_issue = false } })

  -- Record, through vim.uv, each fsync of a path, and whether the review's
  -- directory existed by then
  local uv = vim.uv
  local original_open, original_fsync = uv.fs_open, uv.fs_fsync
  local paths, synced = {}, {}
  uv.fs_open = function(p, ...)
    local fd, err, name = original_open(p, ...)
    if type(fd) == 'number' then paths[fd] = p end
    return fd, err, name
  end
  uv.fs_fsync = function(fd, ...)
    table.insert(synced, {
      path = paths[fd],
      review_exists = uv.fs_stat(root .. '/.quickfix-review') ~= nil,
    })
    return original_fsync(fd, ...)
  end

  local original_input = vim.fn.input
  vim.fn.input = function() return 'a comment' end
  local buf
  local ok, err = pcall(function()
    vim.cmd('enew!')
    vim.cmd('edit ' .. vim.fn.fnameescape(path))
    buf = vim.api.nvim_get_current_buf()
    vim.fn.cursor(2, 1)
    qf.add_comment('NOTE')
  end)
  uv.fs_open, uv.fs_fsync = original_open, original_fsync
  vim.fn.input = original_input
  -- Leave an empty buffer behind, not an earlier test's deleted file
  vim.cmd('enew!')
  if buf then vim.cmd('bwipeout! ' .. buf) end
  vim.cmd('cd ' .. vim.fn.fnameescape(original_cwd))
  vim.env.XDG_DATA_HOME = original_data_home
  if not ok then error(err, 0) end

  local log_dir = root .. '/.quickfix-review/events'
  local added = false
  for _, rec in ipairs(test_helper.log_records(log_dir)) do
    if rec.op == 'add' then added = true end
  end
  assert.truthy(added, 'the add reached the journal')

  local root_synced = false
  for _, s in ipairs(synced) do
    if s.path == root and s.review_exists then root_synced = true end
  end
  assert.truthy(root_synced, 'the repo root was fsynced after .quickfix-review existed')
end)

test_helper.cleanup_test_environment()

return assert
