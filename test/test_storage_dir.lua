-- Tests for the per-project storage directory: project roots, :cd switching,
-- and the deprecated storage_file option
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning storage dir tests...')

local qf = test_helper.setup_test_environment()
local original_cwd = vim.fn.getcwd(-1, -1)
local original_data_home = vim.env.XDG_DATA_HOME

local function mods()
  return require('review.config'), require('review.store'), require('review.utils')
end

-- Point stdpath('data') at an empty temp dir, so the legacy file and the
-- default storage dirs are this test's alone
local function fresh_data()
  local dir = vim.fn.tempname() .. '-data'
  vim.fn.mkdir(dir, 'p')
  vim.env.XDG_DATA_HOME = dir
  return dir
end

-- Run git in `dir` hermetically: no global or system config, a fixed
-- identity, no signing. Returns the vim.system result.
local function git_in(dir, ...)
  local cmd = { 'git', '-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false',
    '-c', 'init.defaultBranch=main', ... }
  return vim.system(cmd, { text = true, env = { GIT_CONFIG_GLOBAL = '/dev/null', GIT_CONFIG_NOSYSTEM = '1' } })
    :wait()
end

-- git in `dir`, which must succeed; returns its stdout
local function git(dir, ...)
  local r = git_in(dir, ...)
  assert.equals(r.code, 0, 'git ' .. table.concat({ ... }, ' ') .. ': ' .. tostring(r.stderr))
  return r.stdout
end

local function git_init(dir)
  vim.fn.mkdir(dir, 'p')
  git(dir, 'init', '-q')
end

-- A temp git repo holding one file; returns its real path and the file.
-- git init runs before the plugin ever asks for the toplevel (it caches).
local function make_repo(name)
  local dir = vim.fn.tempname() .. '-' .. name
  vim.fn.mkdir(dir, 'p')
  git_init(dir)
  local real = vim.uv.fs_realpath(dir)
  local file = real .. '/' .. name .. '.txt'
  vim.fn.writefile({ 'line 1', 'line 2', 'line 3' }, file)
  return real, file
end

-- A temp dir that is not in a git repo, holding one file; returns its real
-- path and the file (its review is in stdpath_dir)
local function make_plain(name)
  local dir = vim.fn.tempname() .. '-' .. name
  vim.fn.mkdir(dir, 'p')
  local real = vim.uv.fs_realpath(dir)
  local file = real .. '/' .. name .. '.txt'
  vim.fn.writefile({ 'line 1', 'line 2', 'line 3' }, file)
  return real, file
end

local function cd(dir)
  vim.cmd('cd ' .. vim.fn.fnameescape(dir))
end

-- Storage dir of the non-git project whose root is `root`, under
-- stdpath('data')
local function stdpath_dir(root)
  return vim.env.XDG_DATA_HOME .. '/nvim/review/' .. vim.fn.fnamemodify(root, ':t') .. '-'
    .. vim.fn.sha256(root):sub(1, 12)
end

-- Storage dir of the git repo whose toplevel is `root`: in the repo
local function repo_dir(root)
  return root .. '/.review'
end

-- Simulate quitting and reopening Neovim in the current cwd, with no
-- storage_file (the per-project mode). `before` (optional) runs once the
-- modules are unloaded, before setup (its first sync): to wrap a fresh module.
local function restart(opts, before)
  for name, _ in pairs(package.loaded) do
    if name:match('^review') then package.loaded[name] = nil end
  end
  if before then before() end
  qf = require('review')
  qf.setup(vim.tbl_extend('force', { keymaps = { add_issue = false } }, opts or {}))
  return qf
end

local function capture_notify(fn)
  local calls = {}
  local original = vim.notify
  vim.notify = function(msg, level) table.insert(calls, { msg = msg, level = level }) end
  local ok, err = pcall(fn)
  vim.notify = original
  if not ok then error(err, 0) end
  return calls
end

local function mentioning(calls, text)
  local found = {}
  for _, c in ipairs(calls) do
    if c.msg:find(text, 1, true) then table.insert(found, c) end
  end
  return found
end

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local content = fh:read('*a')
  fh:close()
  return content
end

-- The live records in the event log at `log_path`
local function saved(log_path)
  return test_helper.saved(log_path)
end

local function note(file, body)
  local _, store = mods()
  assert.truthy(store.add({ filename = file, lnum = 1, kind = 'note', body = body }), 'added ' .. body)
end

local function extmarks(buf)
  local _, _, utils = mods()
  return #vim.api.nvim_buf_get_extmarks(buf, utils.get_ns_id(), 0, -1, {})
end

-- Every test starts from a fresh data dir, back in the original cwd, on a
-- buffer with no file (a leftover file buffer would pick its own review for
-- the one-shot commands, see scope.lua), and leaves the same way. It starts
-- on an explicit storage_file, so its first :cd
-- doesn't already switch storage under the previous test's setup.
local function storage_test(name, fn)
  assert.run_test(name, function()
    fresh_data()
    cd(original_cwd)
    vim.cmd('enew!')
    restart({ storage_file = test_helper.storage_file })
    local ok, err = pcall(fn)
    cd(original_cwd)
    vim.env.XDG_DATA_HOME = original_data_home
    if not ok then error(err, 0) end
  end)
end

storage_test('in a git repo the default dir is <root>/.review, with local/ for the untracked files', function()
  local a = make_repo('proj')
  cd(a)
  restart()
  local _, store = mods()
  local expected = a .. '/.review'
  assert.equals(store.dir(), expected, 'storage dir')
  assert.equals(store.events_dir(), expected .. '/events', 'journal')
  assert.equals(store.root(), a, 'project root')
  local loc = require('review.store.location').resolve()
  assert.truthy(loc.in_repo, 'in the repo')
  assert.truthy(loc.per_project, 'per project')
  assert.equals(loc.lock, expected .. '/local/lock', 'mkdir lock')
  assert.equals(loc.flock, expected .. '/local/journal.lock', 'flock')
  assert.equals(loc.snapshots, expected .. '/snapshots', 'snapshots')
  assert.equals(loc.tmp, expected .. '/local/tmp', 'tmp')
  assert.falsy(vim.uv.fs_stat(expected), 'nothing created before the first write')
end)

storage_test('outside git the default dir is stdpath(data)/review/<basename>-<sha256 prefix>', function()
  local data = fresh_data()
  local a = make_plain('plainproj')
  cd(a)
  restart()
  local _, store = mods()
  local expected = data .. '/nvim/review/' .. vim.fn.fnamemodify(a, ':t') .. '-'
    .. vim.fn.sha256(a):sub(1, 12)
  assert.equals(expected, stdpath_dir(a), 'stdpath_dir')
  assert.equals(store.dir(), expected, 'storage dir')
  assert.equals(store.events_dir(), expected .. '/events', 'journal')
  assert.equals(store.root(), a, 'project root')
  local loc = require('review.store.location').resolve()
  assert.falsy(loc.in_repo, 'not in a repo')
  assert.truthy(loc.per_project, 'per project')
  assert.equals(loc.lock, expected .. '/lock', 'mkdir lock')
  assert.equals(loc.flock, expected .. '/journal.lock', 'flock')
  assert.equals(loc.snapshots, expected .. '/snapshots', 'snapshots')
  assert.equals(loc.tmp, nil, 'no tmp dir')
end)

storage_test('two repos get different dirs and their comments stay apart', function()
  local a, file_a = make_repo('alpha')
  local b, file_b = make_repo('beta')
  cd(a)
  restart()
  local _, store = mods()
  note(file_a, 'in alpha')
  local path_a = store.events_dir()

  cd(b)
  local path_b = store.events_dir()
  assert.not_equals(path_b, path_a, 'different storage files')
  assert.length(store.all(), 0, 'alpha comment not visible in beta')
  note(file_b, 'in beta')

  local on_a, on_b = saved(path_a), saved(path_b)
  assert.length(on_a, 1, 'alpha file holds one comment')
  assert.equals(on_a[1].body, 'in alpha', 'alpha holds its own')
  assert.length(on_b, 1, 'beta file holds one comment')
  assert.equals(on_b[1].body, 'in beta', 'beta holds its own')
end)

storage_test('the default store follows a :cd: each add lands in the review of its directory', function()
  local a, file_a = make_repo('epsilon')
  local b, file_b = make_repo('zeta')
  cd(a)
  restart()
  local state = require('review.store.state')
  assert.equals(state.current(), state.default(), 'the default store is working')
  note(file_a, 'before the cd')
  cd(b)
  note(file_b, 'after the cd')
  local on_a, on_b = saved(repo_dir(a) .. '/events'), saved(repo_dir(b) .. '/events')
  assert.length(on_a, 1, 'the first repo holds one comment')
  assert.equals(on_a[1].body, 'before the cd', 'made before the cd')
  assert.length(on_b, 1, 'the second repo holds one comment')
  assert.equals(on_b[1].body, 'after the cd', 'made after the cd')
end)

storage_test(':ReviewList lists the review of the file it opened from, not the cwd\'s; a file keeps the sign of its own repo', function()
  local a, file_a = make_repo('gamma')
  local b, file_b = make_repo('delta')
  cd(a)
  restart()
  local _, store = mods()
  vim.cmd('edit ' .. vim.fn.fnameescape(file_a))
  local buf = vim.api.nvim_get_current_buf()
  local ok, err = pcall(function()
    note(file_a, 'gamma note')
    assert.truthy(extmarks(buf) > 0, 'sign placed in gamma')

    cd(b)
    note(file_b, 'delta note')
    assert.truthy(extmarks(buf) > 0, 'sign kept after :cd to delta: the file is gamma\'s')
    assert.length(store.all(), 1, 'the cwd\'s review is delta\'s: one comment')
    assert.equals(store.all()[1].body, 'delta note', 'the cwd\'s review holds delta\'s')

    -- Editing gamma's file with the cwd in delta: gamma's comments only
    local rows = test_helper.picker_rows()
    assert.length(rows, 1, 'the picker lists gamma\'s one comment')
    assert.truthy(rows[1].text:find('gamma note', 1, true), 'it is gamma\'s: ' .. rows[1].text)

    -- From a buffer with no file, the cwd's review
    vim.cmd('enew!')
    rows = test_helper.picker_rows()
    assert.length(rows, 1, 'the picker lists delta\'s one comment')
    assert.truthy(rows[1].text:find('delta note', 1, true), 'it is delta\'s: ' .. rows[1].text)
  end)
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
  if not ok then error(err, 0) end
end)

-- An open :ReviewList stays on the review it opened on: after :cd, a delete
-- lands in that review only, only its changes (from here or from another
-- Neovim, seen on the next sync though no buffer shows it) refresh it, and a
-- closed picker no longer refreshes
storage_test('an open :ReviewList acts on and follows only the review it opened on', function()
  local a, file_a = make_repo('list-a')
  local b, file_b = make_repo('list-b')
  cd(a)
  restart()
  local scope = require('review.scope')
  local state = require('review.store.state')
  local _, store = mods()
  vim.cmd('edit ' .. vim.fn.fnameescape(file_a))
  local buf = vim.api.nvim_get_current_buf()
  local ok, err = pcall(function()
    note(file_a, 'a one')
    note(file_a, 'a two')
    cd(b)
    note(file_b, 'b one')
    cd(a)
    local one_id
    for _, c in ipairs(store.all()) do if c.body == 'a one' then one_id = c.id end end
    local loc_a = scope.capture(scope.for_file(file_a)).loc
    test_helper.with_telescope(function(t)
      qf.pick()
      local p = t.picker
      assert.length(p:ids(), 2, 'a\'s two comments')

      -- The project changes while the picker is open
      cd(b)
      assert.length(store.all(), 1, 'the cwd\'s review is b\'s')
      p:select(one_id)
      p:press('dd')
      assert.length(saved(repo_dir(a) .. '/events'), 1, 'the delete landed in a')
      assert.length(saved(repo_dir(b) .. '/events'), 1, 'b is unchanged')
      assert.length(store.all(), 1, 'b\'s comments are unchanged')
      assert.length(p:ids(), 1, 'the picker lists a\'s remaining comment')

      -- A change to b does not refresh it; one to a does (the refresh the
      -- delete itself queued runs first)
      vim.wait(50)
      local finder = p.finder
      note(file_b, 'b two')
      vim.wait(50)
      assert.truthy(p.finder == finder, 'a change to b did not refresh the picker')
      local from_a = scope.run(scope.capture(scope.for_file(file_a)), store.add,
        { filename = file_a, lnum = 2, kind = 'note', body = 'a three' })
      assert.truthy(from_a, 'added in a')
      vim.wait(200, function() return #p:ids() == 2 end)
      assert.length(p:ids(), 2, 'a change to a refreshed the picker')

      -- Another Neovim's change to a, with no buffer showing a's files: the
      -- sync the held review gets reads it
      vim.cmd('enew!')
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
      local other = { store = state.new({ review = function() return loc_a end }) }
      local added, why = scope.run(other, store.add, { filename = file_a, lnum = 3, kind = 'note', body = 'a four' })
      assert.truthy(added, 'another process added in a: ' .. tostring(why))
      scope.sync_displayed()
      vim.wait(200, function() return #p:ids() == 3 end)
      assert.length(p:ids(), 3, 'the sync of the held review refreshed the picker')

      -- Closed: a refresh queued before it does nothing, and nothing after
      -- it refreshes the picker
      finder = p.finder
      scope.run(scope.capture(scope.for_file(file_a)), store.add,
        { filename = file_a, lnum = 2, kind = 'note', body = 'a five' })
      vim.api.nvim_buf_delete(p.bufnr, { force = true })
      vim.wait(50)
      assert.truthy(p.finder == finder, 'a refresh queued before the close did nothing')
      assert.truthy(scope.run(other, store.add, { filename = file_a, lnum = 3, kind = 'note', body = 'a six' }),
        'another process added in a again')
      scope.sync_displayed()
      vim.wait(50)
      assert.truthy(p.finder == finder, 'a closed picker is not refreshed')
    end)
  end)
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
  if not ok then error(err, 0) end
end)

-- :ReviewTrash lists the trash of the file it opened from (the cwd's from a
-- buffer with no file) and keeps it after a project switch: Enter on one of
-- its rows before the redraw restores it in that review only, the next
-- redraw lists that review's remaining trash, another review's changes
-- never refresh it, and a closed picker is not refreshed
storage_test(':ReviewTrash acts on and follows only the review it opened on', function()
  local a, file_a = make_repo('trash-a')
  local b, file_b = make_repo('trash-b')
  cd(a)
  restart()
  local scope = require('review.scope')
  local _, store = mods()
  note(file_a, 'a one')
  note(file_a, 'a two')
  local id_one, id_two = store.all()[1].id, store.all()[2].id
  assert.equals(store.remove(id_one), 1, 'removed in a')
  assert.equals(store.remove(id_two), 1, 'removed in a')
  cd(b)
  note(file_b, 'in b')
  local id_b = store.all()[1].id
  assert.equals(store.remove(id_b), 1, 'removed in b')
  local function in_a(fn, ...) return scope.run(scope.capture(scope.for_file(file_a)), fn, ...) end
  local function live(events) return #saved(events) end
  test_helper.with_telescope(function(state)
    local function ids(p) return vim.tbl_map(function(e) return e.value end, p.results) end

    -- From a's file with the cwd in b: a's trash. From no file: b's
    vim.cmd('edit ' .. vim.fn.fnameescape(file_a))
    local file_buf = vim.api.nvim_get_current_buf()
    qf.show_trash()
    assert.truthy(vim.deep_equal(ids(state.picker), { id_two, id_one }),
      "a's trash from a's file: " .. vim.inspect(ids(state.picker)))
    vim.api.nvim_buf_delete(state.picker.bufnr, { force = true })
    vim.cmd('enew!')
    pcall(vim.api.nvim_buf_delete, file_buf, { force = true })
    qf.show_trash()
    assert.truthy(vim.deep_equal(ids(state.picker), { id_b }),
      "b's trash from no file: " .. vim.inspect(ids(state.picker)))
    vim.api.nvim_buf_delete(state.picker.bufnr, { force = true })

    -- Opened on a from no file, then the project changes
    cd(a)
    qf.show_trash()
    local p = state.picker
    assert.truthy(vim.deep_equal(ids(p), { id_two, id_one }), "a's trash: " .. vim.inspect(ids(p)))
    cd(b)
    p.on_enter()
    assert.length(store.all(), 0, 'nothing restored in b')
    assert.equals(live(repo_dir(a) .. '/events'), 1, 'the newest row was restored in a')
    assert.equals(live(repo_dir(b) .. '/events'), 0, 'b still has nothing live')
    vim.wait(200, function() return vim.deep_equal(ids(p), { id_one }) end)
    assert.truthy(vim.deep_equal(ids(p), { id_one }), "a's remaining trash: " .. vim.inspect(ids(p)))

    -- A change to b does not refresh it; one to a does
    local finder = p.finder
    assert.equals(store.restore({ id_b }).restored, 1, 'restored in b')
    vim.wait(50)
    assert.truthy(p.finder == finder, 'a change to b did not refresh the picker')
    assert.truthy(in_a(store.remove, id_two), 'removed in a again')
    vim.wait(200, function() return #ids(p) == 2 end)
    assert.truthy(vim.deep_equal(ids(p), { id_two, id_one }), "a's trash again: " .. vim.inspect(ids(p)))

    -- Closed: a redraw queued before it does nothing, and none follows
    finder = p.finder
    assert.truthy(in_a(store.restore, { id_one }), 'restored in a')
    vim.api.nvim_buf_delete(p.bufnr, { force = true })
    vim.wait(50)
    assert.truthy(p.finder == finder, 'a redraw queued before the close did nothing')
    assert.truthy(in_a(store.restore, { id_two }), 'restored in a')
    vim.wait(50)
    assert.truthy(p.finder == finder, 'a closed picker is not refreshed')
  end)
end)

-- A change to the review made through the cwd's store, while the picker holds
-- the same review through another, is read before the redraw
storage_test('an open :ReviewTrash redraws a restore made through the cwd after a :cd into its review', function()
  local a, file_a = make_repo('trash-cd-a')
  local b = make_repo('trash-cd-b')
  cd(a)
  restart()
  local _, store = mods()
  note(file_a, 'a one')
  note(file_a, 'a two')
  local id_one, id_two = store.all()[1].id, store.all()[2].id
  assert.equals(store.remove(id_one), 1, 'removed in a')
  assert.equals(store.remove(id_two), 1, 'removed in a')
  cd(b)
  test_helper.with_telescope(function(state)
    local function ids(p) return vim.tbl_map(function(e) return e.value end, p.results) end
    vim.cmd('edit ' .. vim.fn.fnameescape(file_a))
    local file_buf = vim.api.nvim_get_current_buf()
    qf.show_trash()
    local p = state.picker
    assert.truthy(vim.deep_equal(ids(p), { id_two, id_one }), "a's trash: " .. vim.inspect(ids(p)))

    cd(a)
    qf.restore_comment(id_two)
    vim.wait(200, function() return vim.deep_equal(ids(p), { id_one }) end)
    assert.truthy(vim.deep_equal(ids(p), { id_one }), "a's remaining trash: " .. vim.inspect(ids(p)))
    vim.api.nvim_buf_delete(p.bufnr, { force = true })
    vim.cmd('enew!')
    pcall(vim.api.nvim_buf_delete, file_buf, { force = true })
  end)
end)

-- track memoises path keys: a relative name must resolve against the new
-- cwd after a :cd, with no restart in between
storage_test('after a :cd, a relative filename resolves against the new cwd', function()
  local track = require('review.track')
  local signs = require('review.signs')
  local _, store = mods()
  local dirs, ids = {}, {}
  for _, name in ipairs({ 'A', 'B' }) do
    local dir = vim.fn.tempname() .. '-' .. name
    vim.fn.mkdir(dir, 'p')
    dir = vim.uv.fs_realpath(dir)
    vim.fn.writefile({ 'line 1', 'line 2' }, dir .. '/rel.txt')
    note(dir .. '/rel.txt', 'in ' .. name)
    dirs[name] = dir
  end
  for _, c in ipairs(store.all()) do
    if c.body == 'in A' then ids.A = c.id elseif c.body == 'in B' then ids.B = c.id end
  end
  assert.truthy(ids.A and ids.B, 'both comments listed')

  cd(dirs.A)
  local at_a = track.positions('rel.txt')
  assert.truthy(at_a[ids.A], "A's comment in A")
  assert.falsy(at_a[ids.B], "B's comment not in A")

  cd(dirs.B)
  local at_b = track.positions('rel.txt')
  assert.truthy(at_b[ids.B], "B's comment in B")
  assert.falsy(at_b[ids.A], "A's comment not in B")

  vim.cmd('edit ' .. vim.fn.fnameescape(dirs.B .. '/rel.txt'))
  local buf = vim.api.nvim_get_current_buf()
  signs.draw_file(buf, 'rel.txt')
  assert.truthy(extmarks(buf) > 0, "B's sign placed")
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
end)

-- :cd into a project whose review can't be read: the other project's comments
-- must not stay visible, and nothing may be written into the bad review
for _, case in ipairs({ 'log' }) do
  storage_test(':cd into a project with an unreadable ' .. case .. ' empties the view and refuses writes', function()
    local a, file_a = make_repo('pi')
    local b, file_b = make_repo('rho')
    local base = vim.fn.tempname() .. '-dirs'
    local function dir_of(root) return base .. '/' .. vim.fn.fnamemodify(root, ':t') end
    local dir_b = dir_of(b)
    vim.fn.mkdir(dir_b, 'p')
    local bad_log = '{"op":"add","not":"a header"}\n'
    vim.fn.mkdir(dir_b .. '/events', 'p')
    local fh = io.open(dir_b .. '/events/000001.jsonl', 'wb')
    assert.truthy(fh, 'bad log opened')
    fh:write(bad_log)
    fh:close()

    cd(a)
    restart({ storage_dir = dir_of })
    local _, store = mods()
    vim.cmd('edit ' .. vim.fn.fnameescape(file_a))
    local buf = vim.api.nvim_get_current_buf()
    note(file_a, 'pi note')
    assert.truthy(extmarks(buf) > 0, 'sign placed in pi')

    local calls = capture_notify(function() cd(b) end)
    assert.length(store.all(), 0, 'pi comment not visible in rho')
    assert.equals(extmarks(buf), 0, 'pi sign gone')
    assert.length(test_helper.picker_rows(), 0, 'picker empty')
    local errors = mentioning(calls, 'will not be modified')
    assert.length(errors, 1, 'one error notice')
    assert.equals(errors[1].level, vim.log.levels.ERROR, 'at ERROR level')

    calls = capture_notify(function()
      assert.falsy(store.add({ filename = file_b, lnum = 1, kind = 'note', body = 'rho note' }), 'add refused')
      assert.length(store.all(), 0, 'still empty')
    end)
    assert.length(mentioning(calls, 'will not be modified'), 0, 'not reported again')
    if case == 'log' then
      assert.equals(read_bytes(dir_b .. '/events/000001.jsonl'), bad_log, 'bad log untouched')
    else
      assert.falsy(vim.uv.fs_stat(dir_b .. '/events'), 'no journal created')
    end

    cd(a)
    local list = store.all()
    assert.length(list, 1, 'pi comment back')
    assert.equals(list[1].body, 'pi note', 'its own comment')
    assert.truthy(extmarks(buf) > 0, 'sign back after :cd to pi')
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end)
end

storage_test(':lcd does not switch the project', function()
  local a, file_a = make_repo('eps')
  local b = make_repo('zeta')
  cd(a)
  restart()
  local _, store = mods()
  note(file_a, 'eps note')
  local events = store.events_dir()
  vim.cmd('lcd ' .. vim.fn.fnameescape(b))
  assert.equals(store.events_dir(), events, 'same journal after :lcd')
  assert.length(store.all(), 1, 'same comments')
end)

storage_test('storage_dir as a function gets the resolved root', function()
  local a = make_repo('eta')
  local link = vim.fn.tempname() .. '-eta-link'
  assert.truthy(vim.uv.fs_symlink(a, link), 'symlink created')
  local got
  local target = vim.fn.tempname() .. '-custom'
  cd(link)
  restart({ storage_dir = function(root) got = root return target end })
  local _, store = mods()
  assert.equals(got, a, 'root passed with symlinks resolved')
  assert.equals(store.events_dir(), target .. '/events', 'custom dir used')
  os.remove(link)
end)

storage_test('storage_dir as a string is used as-is, created on first write', function()
  local a, file_a = make_repo('theta')
  local target = vim.fn.tempname() .. '-custom/nested'
  cd(a)
  restart({ storage_dir = target })
  local _, store = mods()
  assert.equals(store.events_dir(), target .. '/events', 'string dir used')
  note(file_a, 'theta note')
  assert.length(saved(target .. '/events'), 1, 'written into the new dir')
end)

storage_test('a storage_dir that cannot be created: setup and add report an error, never throw', function()
  local a, file_a = make_repo('sigma')
  local b = make_repo('tau')
  local blocker = vim.fn.tempname() .. '-blocker'
  vim.fn.writefile({ 'a file, not a dir' }, blocker)
  local target = blocker .. '/sub/dir'
  cd(a)
  local ok, err
  local calls = capture_notify(function()
    ok, err = pcall(restart, { storage_dir = target })
  end)
  assert.truthy(ok, 'setup did not throw: ' .. tostring(err))
  local _, store = mods()
  local added
  calls = capture_notify(function()
    ok, err = pcall(function()
      added = store.add({ filename = file_a, lnum = 1, kind = 'note', body = 'sigma note' })
    end)
  end)
  assert.truthy(ok, 'add did not throw: ' .. tostring(err))
  assert.falsy(added, 'add failed')
  local named = mentioning(calls, target)
  assert.truthy(#named > 0, 'error names the dir')
  assert.equals(named[1].level, vim.log.levels.ERROR, 'at ERROR level')
  assert.length(store.all(), 0, 'nothing added')
  assert.equals(vim.fn.isdirectory(target), 0, 'dir not created')
end)

storage_test('an explicit storage_file behaves as before: one file, no dirs', function()
  local data = fresh_data()
  local a = make_repo('rho')
  local b, file_b = make_repo('sigma')
  local file = vim.fn.tempname() .. '-explicit.json'
  cd(a)
  local calls = capture_notify(function() restart({ storage_file = file }) end)
  local _, store = mods()
  assert.equals(store.events_dir(), file .. '.events', 'explicit file used')
  cd(b)
  assert.equals(store.events_dir(), file .. '.events', 'unchanged after :cd')
  note(file_b, 'global')
  cd(a)
  assert.length(store.all(), 1, 'same global review in every project')
  assert.equals(vim.fn.isdirectory(data .. '/nvim/review'), 0, 'no storage dirs created')
  assert.falsy(vim.uv.fs_stat(repo_dir(a)), 'no review dir in repo a')
  assert.falsy(vim.uv.fs_stat(repo_dir(b)), 'no review dir in repo b')
  assert.falsy(vim.uv.fs_stat(repo_dir(test_helper.root)), 'none in the plugin checkout')
  os.remove(file)
end)

-- vim.system replaced by one whose `git rev-parse` fails like a git killed
-- by its timeout while `state.fail` is set; restored afterwards
local function with_failing_git(fn)
  local original = vim.system
  local state = { fail = true }
  vim.system = function(cmd, opts)
    -- state.only: fail only git run in that dir
    if state.fail and vim.tbl_contains(cmd, 'rev-parse') and (not state.only or cmd[3] == state.only) then
      return { wait = function() return { code = 124, signal = 15, stdout = '', stderr = '' } end }
    end
    return original(cmd, opts)
  end
  local ok, err = pcall(fn, state)
  vim.system = original
  if not ok then error(err, 0) end
end

storage_test('a failed git rev-parse is retried: the review ends up in the root\'s dir', function()
  fresh_data()
  local a = make_repo('tau')
  local sub = a .. '/sub'
  vim.fn.mkdir(sub, 'p')
  cd(sub)
  local expected = repo_dir(a)
  with_failing_git(function(git)
    local calls = capture_notify(function() restart() end)
    local _, store = mods()
    local dir
    calls = vim.list_extend(calls, capture_notify(function() dir = store.dir() end))
    assert.truthy(dir ~= expected, 'falls back to the cwd while git fails')
    -- A cwd guess git never confirmed is not a git toplevel: stdpath
    assert.equals(dir, stdpath_dir(sub), 'the cwd guess is kept in stdpath')
    local warns = mentioning(calls, 'git rev-parse failed in ' .. sub)
    assert.length(warns, 1, 'warned once about the fallback')
    assert.equals(warns[1].level, vim.log.levels.WARN, 'at WARN level')

    git.fail = false
    store._set_retry_ns(0)
    assert.equals(store.dir(), expected, 'the root\'s dir once git answers')
    assert.equals(store.root(), a, 'project root')
  end)
end)

storage_test('git failing after it answered keeps the review in the repo (the root it last gave)', function()
  local a = make_repo('tau3')
  local sub = a .. '/sub'
  vim.fn.mkdir(sub, 'p')
  cd(sub)
  restart()
  local _, store = mods()
  assert.equals(store.dir(), repo_dir(a), 'in the repo while git answers')
  -- git's answer for the cwd is cached, so it fails here as git_toplevel
  -- would once the cache is gone: a transient failure
  local utils = require('review.utils')
  local original = utils.git_toplevel
  utils.git_toplevel = function() return nil, true end
  local config = mods()
  local ok, err = pcall(function()
    store._set_retry_ns(0)
    -- '' is the default dir too, but a new option value: resolved again
    config.options.storage_dir = ''
    local calls = capture_notify(function()
      assert.equals(store.dir(), repo_dir(a), 'still in the repo while git fails')
      assert.equals(store.root(), a, 'the root git last gave')
    end)
    assert.length(mentioning(calls, 'git rev-parse failed in ' .. sub), 1, 'the fallback warned about')
  end)
  utils.git_toplevel = original
  config.options.storage_dir = nil
  if not ok then error(err, 0) end
end)

-- In a subdir of a repo, with git failing (the review is in the fallback
-- dir) and the retry window 0: runs `change` with git answering again from
-- the moment the change takes its lock, i.e. after it resolved the project
-- but before its syncs would resolve it again; then `check`, with git
-- failing again so the review is still the fallback dir's.
local function with_window_expiring_mid_change(a, seed, change, check)
  local sub = a .. '/sub'
  vim.fn.mkdir(sub, 'p')
  cd(sub)
  local fallback
  with_failing_git(function(git)
    capture_notify(function() restart() end)
    local _, store = mods()
    fallback = store.dir()
    assert.truthy(fallback ~= repo_dir(a), 'in the fallback dir while git fails')
    if seed then seed(store) end
    store._set_retry_ns(0)
    local lock = require('review.store.lock')
    local original_lock = lock.with_lock
    lock.with_lock = function(...)
      git.fail = false
      return original_lock(...)
    end
    local ok, err = pcall(change, store)
    lock.with_lock = original_lock
    -- Failing again: the review stays in the fallback dir, to be looked at
    git.fail = true
    if not ok then error(err, 0) end
    assert.equals(store.dir(), fallback, 'still the fallback dir')
    check(store, fallback)
  end)
end

storage_test('a retry window expiring mid-change still writes to the project resolved first', function()
  local a, file_a = make_repo('upsilon')
  with_window_expiring_mid_change(a, nil, function(store)
    assert.truthy(store.add({ filename = file_a, lnum = 1, kind = 'note', body = 'mid' }), 'added')
  end, function(store, fallback)
    local list = store.all()
    assert.length(list, 1, 'the add is visible')
    assert.equals(list[1].body, 'mid', 'the comment added')
    assert.length(test_helper.log_ops(fallback .. '/events', 'add'), 1, 'add event in the fallback log')
    assert.falsy(vim.uv.fs_stat(repo_dir(a) .. '/events'), 'nothing written to the root\'s dir')
  end)
end)

storage_test('a retry window expiring mid-change still removes from the project resolved first', function()
  local a, file_a = make_repo('phi')
  local id
  with_window_expiring_mid_change(a, function(store)
    assert.truthy(store.add({ filename = file_a, lnum = 1, kind = 'note', body = 'doomed' }), 'seeded')
    id = store.all()[1].id
  end, function(store)
    assert.equals(store.remove(id), 1, 'one removed')
  end, function(store)
    assert.length(store.all(), 0, 'gone')
  end)
end)

storage_test('a cwd outside git is not warned about', function()
  local dir = vim.fn.tempname() .. '-nogit'
  vim.fn.mkdir(dir, 'p')
  cd(dir)
  local calls = capture_notify(function()
    restart()
    local _, store = mods()
    store.all()
  end)
  assert.length(mentioning(calls, 'rev-parse'), 0, 'no warning')
  local _, store = mods()
  assert.equals(store.root(), vim.uv.fs_realpath(dir), 'the cwd is the root')
end)

storage_test('a missing git (ENOENT) is "no repo": no warning and no respawn', function()
  local a = make_repo('sigma')
  cd(a)
  local original = vim.system
  local spawns = 0
  vim.system = function(cmd, opts)
    if vim.tbl_contains(cmd, 'rev-parse') then
      spawns = spawns + 1
      error("ENOENT: no such file or directory (cmd): 'git'")
    end
    return original(cmd, opts)
  end
  local ok, err = pcall(function()
    local calls = capture_notify(function()
      restart()
      local _, store = mods()
      store.all()
    end)
    assert.length(mentioning(calls, 'rev-parse'), 0, 'no rev-parse warning')
    local _, store = mods()
    assert.equals(store.root(), a, 'the cwd is the root')
    local before = spawns
    assert.truthy(before > 0, 'git was tried')
    store._set_retry_ns(0)
    capture_notify(function() store.dir() end)
    assert.equals(spawns, before, 'git not spawned again')
  end)
  vim.system = original
  if not ok then error(err, 0) end
end)

storage_test('a retry window expiring between the snapshot and the add keeps both in one dir', function()
  local a = make_repo('chi2')
  -- A file in no repo has its parent's review, whatever the cwd's fallback
  -- review is (see scope.lua)
  local parent_p, file_p = make_plain('chi2p')
  local sub = a .. '/sub'
  vim.fn.mkdir(sub, 'p')
  cd(sub)
  with_failing_git(function(git)
    -- Only the review's lookup (in the cwd) fails: an add whose own git
    -- context can't be had is refused
    git.only = sub
    capture_notify(function() restart() end)
    local _, store = mods()
    local fallback = store.dir()
    assert.truthy(fallback ~= repo_dir(a), 'in the fallback dir while git fails')
    store._set_retry_ns(0)
    local snapshots = require('review.snapshots')
    local original_put = snapshots.put
    snapshots.put = function(...)
      local sha, perr = original_put(...)
      git.fail = false -- the window expires right after the snapshot
      return sha, perr
    end
    local buf
    local ok, err = pcall(function()
      vim.cmd('edit ' .. vim.fn.fnameescape(file_p))
      buf = vim.api.nvim_get_current_buf()
      vim.fn.cursor(2, 1)
      capture_notify(function() qf.add_comment('NOTE', nil, 'split') end)
    end)
    snapshots.put = original_put
    git.fail = true
    if buf then vim.cmd('bwipeout! ' .. buf) end
    if not ok then error(err, 0) end

    local file_dir = stdpath_dir(parent_p)
    local adds = test_helper.log_records(file_dir .. '/events')
    local sha
    for _, r in ipairs(adds) do
      if r.op == 'add' then sha = r.comment.anchor and r.comment.anchor.sha end
    end
    assert.truthy(sha, 'the add event, with its anchor, in the file\'s parent\'s log')
    assert.truthy(vim.uv.fs_stat(file_dir .. '/snapshots/' .. sha), 'its snapshot in the same dir')
    assert.falsy(vim.uv.fs_stat(fallback .. '/events'), 'no journal in the fallback dir')
    local other = repo_dir(a)
    assert.falsy(vim.uv.fs_stat(other .. '/events'), 'no journal in the root\'s dir')
    assert.falsy(vim.uv.fs_stat(other .. '/snapshots/' .. sha), 'no snapshot in the root\'s dir')
  end)
end)

-- Repo-relative filenames and qfr.lua adopt (bean fgb6)

-- Adopt the review in storage dir `dir` into the current project with
-- store/adopt.lua, then load it with a full sync, as qfr.lua adopt does
-- Returns: ok, and the number of segments copied or the reason it refused
local function adopt_review(dir)
  local ok, res = require('review.store.adopt').adopt(dir)
  if not ok then return false, res end
  local _, store = mods()
  local sok, serr = store.reload()
  assert.truthy(sok, 'the adopted review loads: ' .. tostring(serr))
  return true, res
end

local function ino(path)
  local st = vim.uv.fs_stat(path)
  return st and st.ino
end

-- The segment files in a storage dir's events/, by name
local function segment_files(dir)
  local out = {}
  for _, name in ipairs(vim.fn.readdir(dir .. '/events') or {}) do
    if name:match('^%d+%.jsonl$') then table.insert(out, name) end
  end
  table.sort(out)
  return out
end

storage_test('a file under the root is logged repo-relative, and shown absolute', function()
  local a, file = make_repo('rel')
  vim.fn.mkdir(a .. '/sub', 'p')
  local nested = a .. '/sub/nested.txt'
  vim.fn.writefile({ 'x' }, nested)
  cd(a)
  restart()
  local _, store = mods()
  note(file, 'top')
  note(nested, 'nested')
  local raw = saved(store.events_dir())
  assert.equals(raw[1].filename, 'rel.txt', 'logged relative to the root')
  assert.equals(raw[2].filename, 'sub/nested.txt', 'with forward slashes and no ./')
  local all = store.all()
  assert.equals(all[1].filename, file, 'shown absolute')
  assert.equals(all[2].filename, nested, 'shown absolute')
  assert.equals(qf.comments()[1].filename, file, 'comments() gives absolute filenames')
end)

storage_test('store.get returns the listed comment, absolute and anchored', function()
  local a, file = make_repo('getid')
  cd(a)
  restart()
  local _, store = mods()
  note(file, 'one')
  note(file, 'two')
  for _, c in ipairs(store.all()) do
    local got = store.get(c.id)
    assert.truthy(rawequal(got, c), 'the same table store.all() lists: ' .. c.body)
    assert.equals(got.filename, file, 'absolute filename')
    assert.truthy(got.anchor, 'anchored')
  end
  assert.equals(store.get('no-such-id'), nil, 'nil for an unknown id')
  note(file, 'three')
  local last = store.all()[3]
  assert.truthy(rawequal(store.get(last.id), last), 'a comment added later is found')
end)

storage_test('a file outside the root (or in a sibling sharing its prefix) stays absolute', function()
  -- A project outside git: a review in the repo refuses these files
  local a = make_plain('pi')
  local sibling = a .. '2'
  vim.fn.mkdir(sibling, 'p')
  local sfile = sibling .. '/s.txt'
  vim.fn.writefile({ 'x' }, sfile)
  local outside_dir = vim.fn.tempname() .. '-outside'
  vim.fn.mkdir(outside_dir, 'p')
  local outside = vim.uv.fs_realpath(outside_dir) .. '/o.txt'
  vim.fn.writefile({ 'x' }, outside)
  cd(a)
  restart()
  local _, store = mods()
  note(sfile, 'sibling')
  note(outside, 'outside')
  local raw = saved(store.events_dir())
  assert.equals(raw[1].filename, sfile, 'sibling with the root as a prefix stays absolute')
  assert.equals(raw[2].filename, outside, 'file outside the root stays absolute')
  local all = store.all()
  assert.equals(all[1].filename, sfile, 'shown as logged')
  assert.equals(all[2].filename, outside, 'shown as logged')
end)

storage_test('relative filenames resolve against the root, not the cwd', function()
  local a, file = make_repo('rho')
  vim.fn.mkdir(a .. '/deep', 'p')
  cd(a)
  restart()
  local _, store = mods()
  note(file, 'at root')
  cd(a .. '/deep')
  restart()
  _, store = mods()
  assert.equals(store.root(), a, 'same project from a subdir')
  local all = store.all()
  assert.length(all, 1, 'the comment is there')
  assert.equals(all[1].filename, file, 'resolved against the root, not the cwd')
end)

storage_test(':ReviewHistory shows filenames relative to the cwd, not the root', function()
  local a, file = make_repo('rho3')
  vim.fn.mkdir(a .. '/deep', 'p')
  local deep_file = a .. '/deep/inner.txt'
  vim.fn.writefile({ 'x' }, deep_file)
  cd(a)
  restart()
  note(file, 'at root')
  note(deep_file, 'in deep')
  cd(a .. '/deep')
  restart()
  local rows = require('review').history_rows()
  assert.length(rows, 2, 'two events')
  assert.equals(rows[2].where, 'inner.txt:1', 'relative to the cwd, not the root')
  -- Outside the cwd, so shown absolute (as :. does), not as if in the cwd
  assert.equals(rows[1].where, file .. ':1', 'resolved against the root, not the cwd')
  assert.truthy(rows[1].text:find(file .. ':1', 1, true), 'shown in the line')
end)

-- The lines :ReviewHistory prints for `id`
local function printed_history(id)
  local lines = {}
  local original = _G.print
  _G.print = function(...) table.insert(lines, table.concat(vim.tbl_map(tostring, { ... }), ' ')) end
  local ok, err = pcall(function() require('review').history(id) end)
  _G.print = original
  if not ok then error(err, 0) end
  return lines
end

storage_test(':ReviewHistory on a review without segments says so', function()
  restart({ storage_file = vim.fn.tempname() .. '-history.json' })
  local _, store = mods()
  local events = store.events_dir()
  assert.falsy(vim.uv.fs_stat(events), 'no events folder')
  assert.equals(table.concat(printed_history(), '\n'), 'No review history yet', 'no folder')
  vim.fn.mkdir(events, 'p')
  assert.equals(table.concat(printed_history(), '\n'), 'no segments in ' .. events, 'an empty folder')
end)

storage_test('a log written with absolute filenames loads unchanged, its bytes untouched', function()
  local a, file = make_repo('sigma')
  cd(a)
  restart()
  local _, store = mods()
  -- A review as written before filenames were relative: segment 1 by hand
  local log = require('review.log')
  local jid = log.new_journal_id()
  local events = {
    log.segment_header(jid, 1),
    log.event('add', { comment = { id = 'abs1', filename = file, kind = 'note', body = 'old', lnum = 2,
      end_lnum = 2, created_at = 1 } }),
  }
  local lines = {}
  for i, ev in ipairs(events) do lines[i] = vim.json.encode(ev) end
  local dir = store.dir()
  vim.fn.mkdir(dir .. '/events', 'p')
  local seg = dir .. '/events/000001.jsonl'
  vim.fn.writefile(lines, seg)
  local before = read_bytes(seg)
  restart()
  _, store = mods()
  local all = store.all()
  assert.length(all, 1, 'loaded')
  assert.equals(all[1].filename, file, 'the absolute filename, as before')
  assert.equals(all[1].lnum, 2, 'at its line')
  note(file, 'new')
  assert.equals(read_bytes(seg):sub(1, #before), before, 'the existing events are not rewritten')
  local raw = saved(store.events_dir())
  assert.equals(raw[1].filename, file, 'the old record stays absolute')
  assert.equals(raw[2].filename, 'sigma.txt', 'the new one is relative')
end)

storage_test('qfr.lua adopt after moving the project: the comment is at the same file and line', function()
  local a, file = make_plain('mu')
  cd(a)
  restart()
  local _, store = mods()
  local own = require('review.snapshots').put({ 'line 1', 'line 2', 'line 3' })
  assert.truthy(own, 'a snapshot for the comment')
  assert.truthy(store.add({
    filename = file, lnum = 2, kind = 'issue', body = 'moved', anchor = { sha = own, lnum = 2, end_lnum = 2 },
  }), 'added')
  local old = stdpath_dir(a)
  assert.equals(store.dir(), old, 'in the default dir')
  -- A snapshot no event names, to check it is not copied, beside the
  -- comment's own
  assert.truthy(vim.uv.fs_stat(old .. '/snapshots/' .. own), 'the comment has a snapshot')
  local sha = ('ab'):rep(32)
  vim.fn.mkdir(old .. '/snapshots', 'p')
  vim.fn.writefile({ 'snap' }, old .. '/snapshots/' .. sha)
  cd(original_cwd)
  local moved = a .. '-moved'
  assert.truthy(vim.uv.fs_rename(a, moved), 'project moved')
  moved = vim.uv.fs_realpath(moved)
  cd(moved)
  restart()
  _, store = mods()
  assert.length(store.all(), 0, 'the moved project starts with an empty review')
  local new = store.dir()
  assert.not_equals(new, old, 'in another dir')
  local ok, res = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  local all = store.all()
  assert.length(all, 1, 'the comment is adopted')
  assert.equals(all[1].filename, moved .. '/mu.txt', 'at the same file, in its new place')
  assert.equals(all[1].lnum, 2, 'at the same line')
  assert.equals(saved(store.events_dir())[1].filename, 'mu.txt', 'logged relative')
  -- Copies, never links: the adopted segments are new inodes
  local names = segment_files(old)
  assert.truthy(#names > 0, 'the old review has segments')
  assert.equals(table.concat(segment_files(new), ","), table.concat(names, ","), 'every segment copied')
  for _, name in ipairs(names) do
    assert.equals(read_bytes(new .. '/events/' .. name), read_bytes(old .. '/events/' .. name), name .. ' bytes')
    assert.not_equals(ino(new .. '/events/' .. name), ino(old .. '/events/' .. name), name .. ' is a copy')
  end
  assert.truthy(vim.uv.fs_stat(new .. '/snapshots/' .. own), 'snapshots copied')
  assert.falsy(vim.uv.fs_stat(new .. '/snapshots/' .. sha), 'a snapshot no event names is not copied')
  -- Writes go to the adopted copy only
  local before = read_bytes(old .. '/events/' .. names[#names])
  note(moved .. '/mu.txt', 'after adopt')
  assert.length(store.all(), 2, 'added to the adopted review')
  assert.equals(read_bytes(old .. '/events/' .. names[#names]), before, 'the old review is unchanged')
  assert.length(saved(old .. '/events'), 1, 'the old review still holds one comment')
end)

storage_test('qfr.lua adopt refuses when the current project already has a review', function()
  local a, file_a = make_plain('nu')
  local b, file_b = make_plain('xi2')
  cd(a)
  restart()
  local _, store = mods()
  note(file_a, 'in a')
  local old = store.dir()
  cd(b)
  note(file_b, 'in b')
  local new = store.dir()
  local before = read_bytes(new .. '/events/000001.jsonl')
  local old_before = read_bytes(old .. '/events/000001.jsonl')
  local ok, reason = adopt_review(old)
  assert.falsy(ok, 'refused')
  assert.truthy(reason:find('already has a review', 1, true), 'saying why: ' .. tostring(reason))
  assert.equals(read_bytes(new .. '/events/000001.jsonl'), before, 'the current review is unchanged')
  assert.equals(read_bytes(old .. '/events/000001.jsonl'), old_before, 'the old review is unchanged')
  local all = store.all()
  assert.length(all, 1, 'still only its own comment')
  assert.equals(all[1].body, 'in b', 'its own')
end)

storage_test('qfr.lua adopt killed mid snapshot copy outside Git leaves no corrupt snapshot', function()
  local a, file_a = make_plain('killsrc')
  cd(a)
  restart()
  local sha = require('review.snapshots').put({ 'snapshot line 1', 'snapshot line 2' })
  assert.truthy(sha, 'a snapshot to adopt')
  local _, store0 = mods()
  assert.truthy(store0.add({
    filename = file_a, lnum = 1, kind = 'note', body = 'with a snapshot', anchor = { sha = sha, lnum = 1, end_lnum = 1 },
  }), 'added')
  local old = stdpath_dir(a)
  local bytes = read_bytes(old .. '/snapshots/' .. sha)
  assert.truthy(bytes, 'the old snapshot is on disk')
  local b = make_plain('killdst')
  cd(b)
  restart()
  local _, store = mods()
  local new = store.dir()
  assert.not_equals(new, old, 'adopting into another dir')
  -- A kill mid-write: half of the snapshot's bytes reach the disk, then the
  -- process is gone (here: an error). Only the snapshot's own write is cut
  -- short; the segment copies and the journal's writes go through the same call.
  local real_write = vim.uv.fs_write
  local cut = false
  vim.uv.fs_write = function(fd, data, ...)
    if data == bytes then
      cut = true
      real_write(fd, data:sub(1, math.floor(#data / 2)), ...)
      error('simulated kill mid snapshot copy', 0)
    end
    return real_write(fd, data, ...)
  end
  local ok, res = pcall(adopt_review, old)
  vim.uv.fs_write = real_write
  assert.truthy(cut, 'the snapshot copy was reached')
  assert.falsy(ok and res, 'the cut adopt did not succeed')
  local dir = new .. '/snapshots'
  for _, name in ipairs(vim.fn.isdirectory(dir) == 1 and vim.fn.readdir(dir) or {}) do
    if name:match('^%x+$') and #name == 64 then
      assert.equals(vim.fn.sha256(read_bytes(dir .. '/' .. name)), name, name .. ' hashes to its name')
    end
  end
  local ok2, reason = adopt_review(old)
  assert.falsy(ok2, 'a second adopt is refused')
  assert.truthy(tostring(reason):find('already has a review', 1, true), 'saying why: ' .. tostring(reason))
end)

storage_test('qfr.lua adopt refuses its own dir, a dir with no review, and a storage_file setup', function()
  local a = make_plain('omega')
  local empty = vim.fn.tempname() .. '-empty'
  vim.fn.mkdir(empty, 'p')
  cd(a)
  restart()
  local _, store = mods()
  capture_notify(function()
    local ok, reason = adopt_review(empty)
    assert.falsy(ok, 'a dir with no review is refused')
    assert.truthy(reason:find('no v3 review', 1, true), 'saying why: ' .. reason)
    vim.fn.mkdir(store.dir(), 'p')
    ok, reason = adopt_review(store.dir())
    assert.falsy(ok, 'its own dir is refused')
    assert.truthy(reason:find('own storage dir', 1, true), 'saying why: ' .. reason)
  end)
  restart({ storage_file = test_helper.storage_file })
  _, store = mods()
  local ok, reason = adopt_review(empty)
  assert.falsy(ok, 'refused with an explicit storage_file')
  assert.truthy(reason:find('per-project', 1, true), 'saying why: ' .. reason)
end)

-- Pre-relative absolute filenames and qfr.lua adopt (bean 6t6e)

-- Write, by hand, a review as it was logged before filenames were relative
-- into the storage dir `dir`: segment 1 with an add of each record (absolute
-- filenames). Returns the journal id.
local function write_absolute_review(dir, records)
  local log = require('review.log')
  local jid = log.new_journal_id()
  local lines = { vim.json.encode(log.segment_header(jid, 1)) }
  for _, r in ipairs(records) do
    local c = vim.tbl_extend('force', { kind = 'note', body = r.id, end_lnum = r.lnum, created_at = 1 }, r)
    table.insert(lines, vim.json.encode(log.event('add', { comment = c })))
  end
  vim.fn.mkdir(dir .. '/events', 'p')
  vim.fn.writefile(lines, dir .. '/events/000001.jsonl')
  return jid
end

-- Move the project `a` to `a-moved`, open it and adopt the review in `old`
-- Returns: the moved root, its storage dir, and the store module
local function move_and_adopt(a, old)
  cd(original_cwd)
  local moved = a .. '-moved'
  assert.truthy(vim.uv.fs_rename(a, moved), 'project moved')
  moved = vim.uv.fs_realpath(moved)
  cd(moved)
  restart()
  local _, store = mods()
  assert.length(store.all(), 0, 'the moved project starts with an empty review')
  local ok, res = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  return moved, store.dir(), store
end

-- The decoded lines of the file at `path`
local function lines_of(path)
  local out = {}
  for _, l in ipairs(vim.fn.readfile(path)) do
    if l ~= '' then table.insert(out, vim.json.decode(l)) end
  end
  return out
end

-- The rebase events in the segments of the storage dir `dir`
local function rebases_in(dir)
  local out = {}
  for _, name in ipairs(segment_files(dir)) do
    for _, ev in ipairs(lines_of(dir .. '/events/' .. name)) do
      if ev.op == 'rebase' then table.insert(out, ev) end
    end
  end
  return out
end

local function by_id(list)
  local out = {}
  for _, c in ipairs(list) do out[c.id] = c end
  return out
end

storage_test('qfr.lua adopt remaps absolute filenames logged before they were relative', function()
  local a, file = make_plain('tau')
  local old = stdpath_dir(a)
  write_absolute_review(old, { { id = 'abs1', filename = file, lnum = 2 } })
  local old_seg = read_bytes(old .. '/events/000001.jsonl')
  local moved, new, store = move_and_adopt(a, old)
  local all = store.all()
  assert.length(all, 1, 'the comment is adopted')
  assert.equals(all[1].filename, moved .. '/tau.txt', 'at the same file, in its new place')
  assert.equals(all[1].lnum, 2, 'at the same line')
  local here = require('review.track').positions(moved .. '/tau.txt')
  assert.truthy(here.abs1, 'positions of the moved file list the adopted comment')
  local seg = read_bytes(new .. '/events/000001.jsonl')
  assert.equals(seg:sub(1, #old_seg), old_seg, 'the copied events are not rewritten')
  assert.equals(read_bytes(old .. '/events/000001.jsonl'), old_seg, 'the old review is unchanged')
  assert.equals(saved(store.events_dir())[1].filename, file, 'the record still names the old path')
  local evs = lines_of(new .. '/events/000001.jsonl')
  assert.equals(evs[#evs].op, 'rebase', 'a rebase event is appended')
  assert.equals(evs[#evs].from_root, a, 'from the old root')
  assert.length(rebases_in(old), 0, 'none in the old review')
  restart()
  _, store = mods()
  all = store.all()
  assert.length(all, 1, 'loaded again')
  assert.equals(all[1].filename, moved .. '/tau.txt', 'still remapped after a restart')
  local rows = require('review').history_rows('abs1')
  assert.equals(rows[1].where, 'tau.txt:2', 'history shows it under the new root')
end)

storage_test('an absolute path outside the old root is unchanged after adopt', function()
  local a, file = make_plain('ups')
  local sibling = a .. '2'
  vim.fn.mkdir(sibling, 'p')
  vim.fn.writefile({ 'x', 'y' }, sibling .. '/s.txt')
  local outside = vim.uv.fs_realpath(vim.fn.fnamemodify(vim.fn.tempname(), ':h')) .. '/ups-out.txt'
  vim.fn.writefile({ 'x', 'y' }, outside)
  local old = stdpath_dir(a)
  write_absolute_review(old, {
    { id = 'under', filename = file, lnum = 1 },
    { id = 'sib', filename = sibling .. '/s.txt', lnum = 2 },
    { id = 'out', filename = outside, lnum = 2 },
  })
  local moved, new, store = move_and_adopt(a, old)
  local all = by_id(store.all())
  assert.equals(all.under.filename, moved .. '/ups.txt', 'a file under the old root is remapped')
  assert.equals(all.sib.filename, sibling .. '/s.txt', 'a sibling sharing the prefix is unchanged')
  assert.equals(all.out.filename, outside, 'a file outside the tree is unchanged')
  assert.length(rebases_in(new), 1, 'one rebase event')
end)

storage_test('a review with only relative filenames gets no rebase event', function()
  local a, file = make_plain('phi')
  cd(a)
  restart()
  local _, store = mods()
  note(file, 'relative')
  local old = store.dir()
  local _, new = move_and_adopt(a, old)
  assert.length(rebases_in(new), 0, 'no rebase event')
end)

storage_test('a dir whose journal holds only an import is accepted by adopt', function()
  local a, file = make_plain('chi')
  cd(a)
  restart()
  local _, store = mods()
  note(file, 'to adopt')
  local old = store.dir()
  local old_jid = vim.json.decode(vim.fn.readfile(old .. '/events/000001.jsonl')[1]).journal_id
  cd(original_cwd)
  local moved = a .. '-moved'
  assert.truthy(vim.uv.fs_rename(a, moved), 'project moved')
  moved = vim.uv.fs_realpath(moved)
  -- A journal holding only a (non-empty) historical import: replay skips
  -- it, so the review holds no comment
  local new = stdpath_dir(moved)
  local log = require('review.log')
  local jid = log.new_journal_id()
  local imported = { id = '00000000000000d1', filename = moved .. '/chi.txt', lnum = 1, end_lnum = 1,
    kind = 'note', body = 'imported', created_at = 1700000000 }
  vim.fn.mkdir(new .. '/events', 'p')
  vim.fn.writefile({
    vim.json.encode(log.segment_header(jid, 1)),
    vim.json.encode(log.event('import', { comments = { imported }, source_sha256 = ('0'):rep(64) })),
  }, new .. '/events/000001.jsonl')
  cd(moved)
  restart()
  _, store = mods()
  assert.equals(store.dir(), new, 'the planted dir')
  assert.length(store.all(), 0, 'empty')
  local ok, reason = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(reason))
  local all = store.all()
  assert.length(all, 1, 'the comment is adopted')
  assert.equals(all[1].body, 'to adopt', 'the comment')
  assert.equals(vim.json.decode(vim.fn.readfile(new .. '/events/000001.jsonl')[1]).journal_id, old_jid,
    'segment 1 is the old journal\'s')
  assert.equals(vim.fn.glob(new .. '/events.replaced-*'), '', 'the empty journal is gone')
  assert.equals(vim.fn.glob(new .. '/events.adopt-*'), '', 'no staging dir is left')

  -- A cleared review is still a review
  local c, file_c = make_plain('psi')
  cd(c)
  note(file_c, 'cleared')
  store.clear()
  local before = read_bytes(store.dir() .. '/events/000001.jsonl')
  capture_notify(function()
    ok, reason = adopt_review(old)
  end)
  assert.falsy(ok, 'a cleared review is refused')
  assert.truthy(reason:find('already has a review', 1, true), 'saying why: ' .. tostring(reason))
  assert.equals(read_bytes(store.dir() .. '/events/000001.jsonl'), before, 'unchanged')

  -- So is one whose imported comments were later cleared, though replay
  -- skips the import and so records no removal
  local d = vim.uv.fs_realpath((make_plain('omg')))
  local d_dir = stdpath_dir(d)
  local rec_d = vim.tbl_extend('force', imported, { filename = d .. '/omg.txt' })
  vim.fn.mkdir(d_dir .. '/events', 'p')
  vim.fn.writefile({
    vim.json.encode(log.segment_header(log.new_journal_id(), 1)),
    vim.json.encode(log.event('import', { comments = { rec_d }, source_sha256 = ('0'):rep(64) })),
    vim.json.encode(log.event('clear', { comments = { rec_d } })),
  }, d_dir .. '/events/000001.jsonl')
  cd(d)
  restart()
  _, store = mods()
  assert.equals(store.dir(), d_dir, 'the planted dir')
  assert.length(store.all(), 0, 'nothing live')
  before = read_bytes(d_dir .. '/events/000001.jsonl')
  capture_notify(function()
    ok, reason = adopt_review(old)
  end)
  assert.falsy(ok, 'an imported-then-cleared review is refused')
  assert.truthy(reason:find('already has a review', 1, true), 'saying why: ' .. tostring(reason))
  assert.equals(read_bytes(d_dir .. '/events/000001.jsonl'), before, 'unchanged')

  -- And one whose imported comment was later deleted or edited
  local function refused_after(name, later)
    local p = vim.uv.fs_realpath((make_plain(name)))
    local p_dir = stdpath_dir(p)
    local rec_p = vim.tbl_extend('force', imported, { filename = p .. '/' .. name .. '.txt' })
    vim.fn.mkdir(p_dir .. '/events', 'p')
    vim.fn.writefile({
      vim.json.encode(log.segment_header(log.new_journal_id(), 1)),
      vim.json.encode(log.event('import', { comments = { rec_p }, source_sha256 = ('0'):rep(64) })),
      vim.json.encode(later(rec_p)),
    }, p_dir .. '/events/000001.jsonl')
    cd(p)
    restart()
    _, store = mods()
    assert.equals(store.dir(), p_dir, 'the planted dir')
    local bytes = read_bytes(p_dir .. '/events/000001.jsonl')
    capture_notify(function()
      ok, reason = adopt_review(old)
    end)
    assert.falsy(ok, name .. ': refused')
    assert.truthy(reason:find('already has a review', 1, true), 'saying why: ' .. tostring(reason))
    assert.equals(read_bytes(p_dir .. '/events/000001.jsonl'), bytes, name .. ': unchanged')
  end
  refused_after('del', function(r) return log.event('delete', { id = r.id, comment = r }) end)
  refused_after('upd', function(r) return log.event('update', { id = r.id, set = { body = 'edited' } }) end)
end)

storage_test('chained adopts: absolute filenames from the first root follow to the last', function()
  local a, file = make_plain('kap')
  local old = stdpath_dir(a)
  write_absolute_review(old, { { id = 'abs1', filename = file, lnum = 3 } })
  local b, b_dir, store = move_and_adopt(a, old)
  note(b .. '/kap.txt', 'in b')
  local c, c_dir
  c, c_dir, store = move_and_adopt(b, b_dir)
  local all = by_id(store.all())
  assert.equals(all.abs1.filename, c .. '/kap.txt', 'the first root\'s comment is under the last root')
  assert.equals(all.abs1.lnum, 3, 'at its line')
  local rebases = rebases_in(c_dir)
  assert.length(rebases, 1, 'one rebase event')
  assert.equals(rebases[1].from_root, a, 'the first root\'s')
end)

-- Every file under `dir`, relative, mapped to its bytes
local function tree(dir)
  local out = {}
  for _, p in ipairs(vim.fn.globpath(dir, '**', true, true)) do
    if vim.fn.isdirectory(p) == 0 then out[p:sub(#dir + 2)] = read_bytes(p) end
  end
  for _, p in ipairs(vim.fn.globpath(dir, '**/.*', true, true)) do
    if vim.fn.isdirectory(p) == 0 then out[p:sub(#dir + 2)] = read_bytes(p) end
  end
  return out
end

-- The temp files (name containing .tmp. or an adopt/replaced staging dir)
-- anywhere under `dir`
local function temps_under(dir)
  local out = {}
  for rel in pairs(tree(dir)) do
    if rel:find('%.tmp%.') or rel:find('adopt%-') or rel:find('replaced%-') then table.insert(out, rel) end
  end
  table.sort(out)
  return out
end

storage_test('a fresh in-repo review: only events/ and snapshots/ are tracked, local/ ignores itself', function()
  local snapshots = require('review.snapshots')
  -- A review to adopt, in place before the repo's first comment
  local plain, plain_file = make_plain('hygsrc')
  cd(plain)
  restart()
  snapshots = require('review.snapshots')
  note(plain_file, 'adopted')
  assert.truthy(snapshots.put({ 'adopted ' .. vim.uv.hrtime() }), 'a snapshot to adopt')
  local old = stdpath_dir(plain)
  local a, file = make_repo('hyg')
  cd(a)
  restart({ segment_max_bytes = 1 })
  local ok, res = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  local _, store = mods()
  snapshots = require('review.snapshots')
  note(file, 'one')
  assert.truthy(snapshots.put({ 'line 1', 'line 2', 'line 3' }), 'snapshot written')
  note(file, 'two')
  note(file, 'three')
  assert.length(store.all(), 4, 'the adopted comment and three more')
  local dir = repo_dir(a)
  assert.equals(read_bytes(dir .. '/local/.gitignore'), '*\n', 'local/ ignores itself')
  assert.equals(read_bytes(dir .. '/events/.gitattributes'), '*.jsonl merge=union\n', 'segments merge by union')
  assert.truthy(#test_helper.segments_of(dir .. '/events') > 1, 'sealed into several segments')
  git(a, 'add', '-A')
  local status = git(a, 'status', '--short', '--ignored', '--', '.review')
  for _, line in ipairs(vim.split(status, '\n', { trimempty = true })) do
    local ok = line:match('^A  %.review/events/') or line:match('^A  %.review/snapshots/')
      or line == '!! .review/local/'
    assert.truthy(ok, 'only events/, snapshots/ and an ignored local/: ' .. line)
  end
  assert.truthy(status:find('!! .review/local/', 1, true), 'local/ is ignored')
  assert.truthy(status:find('A  .review/snapshots/', 1, true), 'the snapshot is tracked')
  assert.truthy(status:find('A  .review/events/.gitattributes', 1, true), 'the marker is tracked')
  assert.equals(vim.uv.fs_stat(a .. '/.gitignore'), nil, 'no root .gitignore')
  assert.equals(vim.uv.fs_stat(a .. '/.gitattributes'), nil, 'no root .gitattributes')
  local adds = test_helper.log_ops(dir .. '/events', 'add')
  assert.length(adds, 4, 'every add is in the repo journal')
  for _, r in ipairs(adds) do
    assert.falsy(r.comment.filename:match('^/'), 'filenames are relative: ' .. r.comment.filename)
    if r.comment.body ~= 'adopted' then assert.equals(r.comment.filename, 'hyg.txt', 'repo-relative') end
  end
  assert.length(temps_under(dir), 0, 'no temp or staging dir left')
end)

storage_test('existing marker files are left byte-identical', function()
  local a, file = make_repo('mrk')
  local dir = repo_dir(a)
  vim.fn.mkdir(dir .. '/local', 'p')
  vim.fn.mkdir(dir .. '/events', 'p')
  vim.fn.writefile({ '# mine', '*' }, dir .. '/local/.gitignore')
  vim.fn.writefile({ '*.jsonl merge=union', '# mine' }, dir .. '/events/.gitattributes')
  local ignore, attrs = read_bytes(dir .. '/local/.gitignore'), read_bytes(dir .. '/events/.gitattributes')
  cd(a)
  restart()
  note(file, 'one')
  assert.equals(read_bytes(dir .. '/local/.gitignore'), ignore, '.gitignore untouched')
  assert.equals(read_bytes(dir .. '/events/.gitattributes'), attrs, '.gitattributes untouched')
end)

storage_test('a failed rename leaves temp files only under local/tmp', function()
  local a, file = make_repo('crash')
  cd(a)
  restart({ segment_max_bytes = 1 })
  note(file, 'one')
  local snapshots = require('review.snapshots')
  local dir = repo_dir(a)
  local real_rename, real_link, real_unlink = vim.uv.fs_rename, vim.uv.fs_link, vim.uv.fs_unlink
  -- A crash between writing the temp and moving it into place: neither the
  -- move nor the cleanup happens
  vim.uv.fs_rename = function() return nil, 'EIO: simulated' end
  vim.uv.fs_link = function() return nil, 'EIO: simulated' end
  vim.uv.fs_unlink = function() return nil, 'EIO: simulated' end
  local real_remove = os.remove
  -- Cleanups before the write still run; only the ones after a failed move
  -- are lost, as in a crash
  local armed = false
  os.remove = function(p) if armed then return nil end return real_remove(p) end
  local real_close = vim.uv.fs_close
  vim.uv.fs_close = function(...) armed = true return real_close(...) end
  local ok, err = pcall(function()
    snapshots.put({ 'crash ' .. vim.uv.hrtime() })
    capture_notify(function() pcall(note, file, 'two') end)
  end)
  vim.uv.fs_rename, vim.uv.fs_link, vim.uv.fs_unlink = real_rename, real_link, real_unlink
  os.remove, vim.uv.fs_close = real_remove, real_close
  if not ok then error(err, 0) end
  assert.truthy(#temps_under(dir) > 0, 'the simulated crash left temps behind')
  for _, rel in ipairs(temps_under(dir)) do
    assert.truthy(rel:match('^local/tmp/'), 'temp under local/tmp: ' .. rel)
  end
  for _, name in ipairs(vim.fn.readdir(dir .. '/events')) do
    assert.truthy(name:match('^%d+%.jsonl$') or name == '.gitattributes', 'nothing else in events/: ' .. name)
  end
  if vim.fn.isdirectory(dir .. '/snapshots') == 1 then
    for _, name in ipairs(vim.fn.readdir(dir .. '/snapshots')) do
      assert.truthy(name:match('^%x+$'), 'nothing else in snapshots/: ' .. name)
    end
  end
end)

storage_test('moving a git repo keeps its review, with no adopt', function()
  local a, file = make_repo('mv')
  cd(a)
  restart()
  note(file, 'kept')
  cd(original_cwd)
  local moved = a .. '-moved'
  assert.truthy(vim.uv.fs_rename(a, moved), 'moved')
  moved = vim.uv.fs_realpath(moved)
  cd(moved)
  restart()
  local _, store = mods()
  assert.equals(store.dir(), moved .. '/.review', 'the review moved with the repo')
  local all = store.all()
  assert.length(all, 1, 'one comment')
  assert.equals(all[1].filename, moved .. '/mv.txt', 'under the new root')
end)

storage_test('two branches adding comments merge by union with no conflict', function()
  local a, file = make_repo('mrg')
  cd(a)
  restart()
  note(file, 'base')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'base')
  git(a, 'checkout', '-q', '-b', 'b')
  restart()
  note(file, 'on b')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'b')
  git(a, 'checkout', '-q', 'main')
  restart()
  local _, store = mods()
  assert.length(store.all(), 1, 'main has the base comment only')
  note(file, 'on main')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'main')
  local r = git_in(a, 'merge', '-q', '--no-edit', 'b')
  assert.equals(r.code, 0, 'merge succeeds: ' .. tostring(r.stderr) .. tostring(r.stdout))
  for _, seg in ipairs(test_helper.segments_of(repo_dir(a) .. '/events')) do
    assert.falsy(read_bytes(seg.path):find('<<<<<<<', 1, true), 'no conflict markers')
  end
  restart()
  _, store = mods()
  local bodies = {}
  for _, c in ipairs(store.all()) do bodies[c.body] = true end
  assert.truthy(bodies.base and bodies['on b'] and bodies['on main'], 'all three comments')
  assert.length(store.all(), 3, 'three comments')
end)

storage_test('two branches that each seal a new segment still merge by union with no conflict', function()
  local a, file = make_repo('seal')
  cd(a)
  restart()
  note(file, 'base')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'base')
  local seg2 = repo_dir(a) .. '/events/000002.jsonl'
  -- Each branch seals 000001 on its own and starts its own 000002
  git(a, 'checkout', '-q', '-b', 'b')
  restart({ segment_max_bytes = 1 })
  note(file, 'b1')
  note(file, 'b2')
  assert.truthy(vim.uv.fs_stat(seg2), 'b started segment 2')
  -- A header written by another process can be formatted differently, so
  -- the two branches' segment 2 headers differ and the merge keeps both.
  -- Spaced, as vim.json.encode never writes it: a fixed key order alone
  -- could match main's header, whose order changes from process to process.
  local lines = vim.fn.readfile(seg2, 'b')
  local h = vim.json.decode(lines[1])
  lines[1] = string.format('{"seg": %d, "journal_id": %q, "v": %d, "op": "header"}', h.seg, h.journal_id, h.v)
  vim.fn.writefile(lines, seg2, 'b')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'b')
  git(a, 'checkout', '-q', 'main')
  restart({ segment_max_bytes = 1 })
  note(file, 'm1')
  note(file, 'm2')
  assert.truthy(vim.uv.fs_stat(seg2), 'main started segment 2')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'main')
  local theirs = git(a, 'show', 'b:.review/events/000002.jsonl')
  assert.truthy(theirs ~= read_bytes(seg2), 'the two segment 2 files differ (an add/add merge)')
  local r = git_in(a, 'merge', '-q', '--no-edit', 'b')
  assert.equals(r.code, 0, 'merge succeeds: ' .. tostring(r.stderr) .. tostring(r.stdout))
  for _, seg in ipairs(test_helper.segments_of(repo_dir(a) .. '/events')) do
    assert.falsy(read_bytes(seg.path):find('<<<<<<<', 1, true), 'no conflict markers')
  end
  local headers = 0
  for _, line in ipairs(vim.fn.readfile(seg2)) do
    if vim.json.decode(line).op == 'header' then headers = headers + 1 end
  end
  assert.equals(headers, 2, 'the merged segment 2 holds both branches\' headers')
  local _, store
  local calls = capture_notify(function()
    restart()
    _, store = mods()
    store.all()
  end)
  for _, c in ipairs(calls) do
    assert.truthy((c.level or 0) < vim.log.levels.WARN, 'no warning or error: ' .. c.msg)
  end
  local bodies = {}
  for _, c in ipairs(store.all()) do table.insert(bodies, c.body) end
  table.sort(bodies)
  assert.equals(table.concat(bodies, ','), 'b1,b2,base,m1,m2', 'every comment from both branches')
end)

-- The bodies of the live comments, sorted
local function bodies_of(list)
  local out = {}
  for _, c in ipairs(list) do table.insert(out, c.body) end
  table.sort(out)
  return out
end

storage_test('checking out another commit under a live store shows that commit\'s comments', function()
  local a, file = make_repo('co')
  cd(a)
  restart()
  local _, store = mods()
  note(file, 'base')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'base')
  -- A branch diverging from base with a longer journal
  git(a, 'checkout', '-q', '-b', 'long')
  note(file, 'x')
  note(file, 'y')
  note(file, 'z')
  note(file, 'w')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'long')
  local calls = {}
  local function sync_to(rev, want, what)
    git(a, 'checkout', '-q', rev)
    vim.list_extend(calls, capture_notify(function()
      assert.equals(table.concat(bodies_of(store.all()), ","), table.concat(want, ","), what)
    end))
  end
  sync_to('main', { 'base' }, 'back on main: base only')
  note(file, 'one')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'one')
  git(a, 'branch', 'short')
  note(file, 'two')
  note(file, 'three')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'three')
  sync_to('short', { 'base', 'one' }, 'a shorter commit')
  sync_to('long', { 'base', 'w', 'x', 'y', 'z' }, 'a diverged branch with a longer journal')
  sync_to('main', { 'base', 'one', 'three', 'two' }, 'a diverged branch with a shorter journal')
  for _, c in ipairs(calls) do
    assert.truthy(c.level ~= vim.log.levels.ERROR, 'no error: ' .. c.msg)
  end
end)

storage_test('a segment rewritten in place, same inode and longer, is reloaded, not read as an append', function()
  local plain, file = make_plain('inplace')
  cd(plain)
  restart()
  local _, store = mods()
  note(file, 'one')
  note(file, 'two')
  assert.equals(table.concat(bodies_of(store.all()), ","), table.concat({ 'one', 'two' }, ","), 'synced')
  local path = test_helper.segments_of(stdpath_dir(plain) .. '/events')[1].path
  local before = vim.uv.fs_stat(path)
  local lines = vim.fn.readfile(path)
  assert.length(lines, 3, 'a header and two adds')
  -- Diverged content: the second add replaced by two others
  local function variant(line, body)
    local r = vim.json.decode(line)
    r.comment.id = r.comment.id .. body
    r.comment.body = body
    r.eid = r.eid .. body
    return vim.json.encode(r)
  end
  local content = table.concat({ lines[1], lines[2], variant(lines[3], 'xx'), variant(lines[3], 'yy') }, '\n') .. '\n'
  assert.truthy(#content > before.size, 'longer than what was read')
  local fh = io.open(path, 'r+b')
  assert.truthy(fh, 'opened in place')
  fh:write(content)
  fh:close()
  local after = vim.uv.fs_stat(path)
  assert.equals(after.ino, before.ino, 'the same inode')
  local calls = capture_notify(function()
    assert.equals(table.concat(bodies_of(store.all()), ","), table.concat({ 'one', 'xx', 'yy' }, ","), 'the rewritten file, loaded again')
  end)
  for _, c in ipairs(calls) do
    assert.truthy(c.level ~= vim.log.levels.ERROR and c.level ~= vim.log.levels.WARN, 'no warning: ' .. c.msg)
  end
  restart()
  _, store = mods()
  assert.equals(table.concat(bodies_of(store.all()), ","), table.concat({ 'one', 'xx', 'yy' }, ","), 'the same after a restart')
end)

-- Sealed segments rewritten under a running Neovim (git merge, checkout,
-- reset, stash pop, or an edit in place). Another Neovim, or git, is
-- simulated by writing segment bytes directly.

-- The live comments' bodies, sorted and joined, after a sync
local function synced_bodies(store)
  return table.concat(bodies_of(store.all()), ',')
end

-- Write `bytes` to `path` as git does: a new file renamed over it (a new inode)
local function replace_file(path, bytes)
  local tmp = path .. '.new'
  local fh = io.open(tmp, 'wb')
  assert.truthy(fh, 'opened ' .. tmp)
  fh:write(bytes)
  fh:close()
  assert.truthy(vim.uv.fs_rename(tmp, path), 'renamed over ' .. path)
end

-- An add event line like `line`, of another comment with this body
local function add_variant(line, body)
  local r = vim.json.decode(line)
  r.comment.id = r.comment.id .. body
  r.comment.body = body
  r.eid = r.eid .. body
  return vim.json.encode(r)
end

-- A header line of segment `seg` of the journal whose segment 1 is `seg1`
local function header_line(seg1, seg)
  local jid = vim.json.decode(vim.fn.readfile(seg1)[1]).journal_id
  return vim.json.encode(require('review.log').segment_header(jid, seg))
end

-- No notification at WARN or above
local function assert_quiet(calls)
  for _, c in ipairs(calls) do
    assert.truthy((c.level or 0) < vim.log.levels.WARN, 'no warning or error: ' .. c.msg)
  end
end

-- How many times journal.replay is called while fn runs
local function counting_replays(fn)
  local journal = require('review.store.journal')
  local original = journal.replay
  local n = 0
  journal.replay = function(...)
    n = n + 1
    return original(...)
  end
  local ok, err = pcall(fn)
  journal.replay = original
  if not ok then error(err, 0) end
  return n
end

-- A review out of git with segment_max_bytes = 1 and the comment 'aaa',
-- whose add sealed segment 1 (the reader is in segment 2).
-- Returns: the events dir, the commented file, the store, segment 1's path
-- and its bytes with 'aaa' changed to 'aab' (the same size)
local function sealed_review(name)
  local plain, file = make_plain(name)
  cd(plain)
  restart({ segment_max_bytes = 1 })
  local _, store = mods()
  note(file, 'aaa')
  assert.equals(table.concat(segment_files(stdpath_dir(plain)), ','), '000001.jsonl,000002.jsonl', 'segment 1 sealed')
  assert.equals(synced_bodies(store), 'aaa', 'synced')
  assert.equals(require('review.store.journal')._reader().seg, 2, 'the reader moved on to segment 2')
  local events = stdpath_dir(plain) .. '/events'
  local seg1 = events .. '/000001.jsonl'
  local changed, n = read_bytes(seg1):gsub('"aaa"', '"aab"')
  assert.equals(n, 1, 'one body to change')
  return events, file, store, seg1, changed
end

storage_test('a sealed segment git rewrote under a running Neovim is loaded again on the next sync', function()
  local _, _, store, seg1 = sealed_review('gitseal')
  local data = read_bytes(seg1)
  local lines = vim.split(data, '\n', { trimempty = true })
  assert.length(lines, 2, 'a header and one add')
  replace_file(seg1, data .. add_variant(lines[2], 'bbb') .. '\n')
  local got
  local calls = capture_notify(function() got = synced_bodies(store) end)
  assert.equals(got, 'aaa,bbb', 'both comments, with no restart')
  assert_quiet(calls)
end)

storage_test('a sealed segment edited in place, with only its ctime changed, is loaded again', function()
  local _, _, store, seg1, changed = sealed_review('ctime')
  local before = vim.uv.fs_stat(seg1)
  local times = vim.fn.tempname()
  vim.fn.writefile({}, times)
  assert.equals(vim.system({ 'touch', '-r', seg1, times }):wait().code, 0, 'times saved')
  vim.uv.sleep(20)
  local fh = io.open(seg1, 'r+b')
  assert.truthy(fh, 'opened in place')
  fh:write(changed)
  fh:close()
  assert.equals(vim.system({ 'touch', '-r', times, seg1 }):wait().code, 0, 'atime and mtime restored')
  local after = vim.uv.fs_stat(seg1)
  assert.equals(after.ino, before.ino, 'the same inode')
  assert.equals(after.size, before.size, 'the same size')
  assert.equals(after.mtime.sec .. '.' .. after.mtime.nsec, before.mtime.sec .. '.' .. before.mtime.nsec,
    'the same mtime')
  assert.truthy(after.ctime.sec ~= before.ctime.sec or after.ctime.nsec ~= before.ctime.nsec, 'a new ctime')
  assert.equals(synced_bodies(store), 'aab', 'the changed text')
end)

storage_test('a sealed segment rewritten right after the read that recorded its identity is loaded again', function()
  local file_mod
  -- At start-up: right after the load's move-on read segment 1 whole, the
  -- reader looks for segment 3
  local events, _, _, seg1, changed = sealed_review('loadrace')
  local h, reader_mod, new
  local starts = 0
  restart({ segment_max_bytes = 1 }, function()
    file_mod = require('review.file')
    h = test_helper.rewrite_before(file_mod, 'read', events .. '/000003.jsonl', seg1, changed)
    reader_mod = require('review.store.reader')
    new = reader_mod.new
    reader_mod.new = function(...)
      starts = starts + 1
      return new(...)
    end
  end)
  h.restore()
  reader_mod.new = new
  local _, store = mods()
  assert.truthy(h.fired, 'rewritten during the load')
  assert.equals(starts, 1, 'one load')
  assert.equals(table.concat(bodies_of(require('review.store.journal').comments()), ','), 'aaa',
    'the load read segment 1 before the rewrite')
  assert.equals(synced_bodies(store), 'aab', 'the next sync shows the changed text')

  -- In a running Neovim: right after the move-on's read of segment 1
  local plain, file = make_plain('moverace')
  cd(plain)
  restart()
  _, store = mods()
  note(file, 'aaa')
  assert.equals(synced_bodies(store), 'aaa', 'synced')
  events = stdpath_dir(plain) .. '/events'
  seg1 = events .. '/000001.jsonl'
  changed = read_bytes(seg1):gsub('"aaa"', '"aab"')
  -- Another Neovim seals segment 1
  replace_file(events .. '/000002.jsonl', header_line(seg1, 2) .. '\n')
  file_mod = require('review.file')
  h = test_helper.rewrite_before(file_mod, 'read', events .. '/000003.jsonl', seg1, changed)
  assert.equals(synced_bodies(store), 'aaa', 'the move-on read segment 1 before the rewrite')
  h.restore()
  assert.truthy(h.fired, 'rewritten during the move-on')
  assert.equals(require('review.store.journal')._reader().seg, 2, 'moved on to segment 2')
  assert.equals(synced_bodies(store), 'aab', 'the next sync shows the changed text')
end)

storage_test('a sealed segment missing mid-checkout is a gap until a copy of it is back', function()
  local _, _, store, seg1 = sealed_review('gap')
  local data = read_bytes(seg1)
  os.remove(seg1)
  local calls = capture_notify(function() store.all() end)
  local gap = mentioning(calls, '000001.jsonl is missing (the journal has a gap)')
  assert.length(gap, 1, 'the gap error')
  assert.equals(gap[1].level, vim.log.levels.ERROR, 'an error')
  -- A byte-identical copy: a new file
  replace_file(seg1, data)
  local got
  local replays = counting_replays(function()
    calls = capture_notify(function() got = store.all() end)
  end)
  assert.equals(replays, 1, 'one reload')
  assert.equals(table.concat(bodies_of(got), ','), 'aaa', 'the same comments')
  assert.length(got, 1, 'no duplicate')
  assert_quiet(calls)
end)

storage_test('a sync reloads for no sealed segment that is unchanged, nor for one another Neovim sealed', function()
  local events, _, store, seg1 = sealed_review('noreload')
  local replays = counting_replays(function()
    for _ = 1, 3 do assert.equals(synced_bodies(store), 'aaa', 'nothing changed') end
  end)
  assert.equals(replays, 0, 'no reload with nothing changed')
  -- Another Neovim adds to segment 2 and seals it, then adds to 3 and seals it
  local add = vim.fn.readfile(seg1)[2]
  local fh = io.open(events .. '/000002.jsonl', 'ab')
  fh:write(add_variant(add, 'bbb') .. '\n')
  fh:close()
  replace_file(events .. '/000003.jsonl', header_line(seg1, 3) .. '\n' .. add_variant(add, 'ccc') .. '\n')
  replace_file(events .. '/000004.jsonl', header_line(seg1, 4) .. '\n')
  local got
  replays = counting_replays(function() got = synced_bodies(store) end)
  assert.equals(replays, 0, 'no reload for segments another Neovim sealed')
  assert.equals(got, 'aaa,bbb,ccc', 'the new comments')
  assert.equals(require('review.store.journal')._reader().seg, 4, 'moved on to segment 4')
end)

storage_test('sealing right after a sealed segment was rewritten warns of nothing, and the next sync loads it', function()
  -- segment_max_bytes = 1: the next comment seals segment 2
  local events, file, store, seg1, changed = sealed_review('sealstale')
  local file_mod = require('review.file')
  -- Rewritten during the sync that reads the append back (the change's
  -- second look for segment 3, after the one before the append), after its
  -- comparison: the seal's read is the first to see it
  local h = test_helper.rewrite_before(file_mod, 'read', events .. '/000003.jsonl', seg1, changed, 2)
  local calls = capture_notify(function() note(file, 'bbb') end)
  h.restore()
  assert.truthy(h.fired, 'rewritten during the add')
  assert.truthy(vim.uv.fs_stat(events .. '/000003.jsonl'), 'segment 2 sealed')
  assert_quiet(calls)
  assert.equals(synced_bodies(store), 'aab,bbb', 'the next sync shows segment 1\'s new text')
end)

storage_test('a review left in stdpath gets one notice; qfr.lua adopt brings it over', function()
  local a, file = make_repo('mig')
  local old = stdpath_dir(a)
  write_absolute_review(old, { { id = 'old1', filename = file, lnum = 2 }, { id = 'old2', filename = file, lnum = 3 } })
  local before = tree(old)
  cd(a)
  local calls = capture_notify(function()
    restart()
    local _, store = mods()
    store.all()
  end)
  local moved = mentioning(calls, 'is now kept in ' .. repo_dir(a))
  assert.length(moved, 1, 'one notice')
  local command = 'nvim --clean -l ' .. vim.fn.shellescape(test_helper.root .. '/scripts/qfr.lua') .. ' adopt '
    .. vim.fn.shellescape(old)
  assert.truthy(moved[1].msg:find('  ' .. command .. '  from the project', 1, true),
    'naming qfr.lua adopt and the old dir: ' .. moved[1].msg)
  assert.truthy(moved[1].msg:find('2 comment', 1, true), 'and the count')
  assert.length(test_helper.segments_of(repo_dir(a) .. '/events'), 0, 'no journal started')
  local ok, res = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  local _, store = mods()
  assert.length(store.all(), 2, 'both comments')
  local after = tree(old)
  -- (adopt holds the source's lock while it copies: an empty journal.lock
  -- may appear; nothing else is added, changed or removed)
  after['journal.lock'] = nil
  for k, v in pairs(after) do assert.equals(v, before[k], 'unchanged in the old dir: ' .. k) end
  for k in pairs(before) do assert.truthy(after[k], 'still in the old dir: ' .. k) end
  restart()
  _, store = mods()
  assert.length(store.all(), 2, 'still two after a restart')
  assert.length(temps_under(repo_dir(a)), 0, 'no temp left')
  -- The headless CLI, run from the repo, reads the adopted review
  local r = vim.system({ vim.v.progpath, '--clean', '-l', test_helper.root .. '/scripts/qfr.lua', 'export' },
    { cwd = a, env = { XDG_DATA_HOME = vim.env.XDG_DATA_HOME }, text = true }):wait()
  assert.equals(r.code, 0, 'export exits 0: ' .. tostring(r.stderr))
  local list = vim.json.decode(r.stdout, { luanil = { object = true } })
  local ids = {}
  for _, c in ipairs(list) do ids[c.id] = true end
  assert.length(list, 2, 'export lists the two adopted comments')
  assert.truthy(ids.old1 and ids.old2, 'by id')
end)

storage_test('adding a comment before qfr.lua adopt makes the adopt refuse', function()
  local a, file = make_repo('migr')
  local old = stdpath_dir(a)
  write_absolute_review(old, { { id = 'old1', filename = file, lnum = 2 } })
  cd(a)
  capture_notify(function() restart() end)
  note(file, 'new here')
  local ok, reason = adopt_review(old)
  assert.falsy(ok, 'refused')
  assert.truthy(tostring(reason):find('already has a review', 1, true), 'saying why: ' .. tostring(reason))
end)

storage_test('a stdpath dir holding only a comments.json gets no "is now kept in" notice', function()
  local a = make_repo('migj')
  local old = stdpath_dir(a)
  vim.fn.mkdir(old, 'p')
  vim.fn.writefile({ '[]' }, old .. '/comments.json')
  cd(a)
  local calls = capture_notify(function()
    restart()
    local _, store = mods()
    store.all()
  end)
  assert.length(mentioning(calls, 'is now kept in'), 0, 'no notice')
end)

storage_test('the moved notice shell-quotes a plugin path and an old dir that contain a space', function()
  -- The plugin root comes from migrate.lua's resolved path, so a symlink
  -- would resolve away the space: load a copy of the plugin instead
  local plugin = vim.fn.tempname() .. ' plug in'
  vim.fn.mkdir(plugin, 'p')
  for _, d in ipairs({ 'lua', 'scripts' }) do
    local r = vim.system({ 'cp', '-R', test_helper.root .. '/' .. d, plugin .. '/' .. d }):wait()
    assert.equals(r.code, 0, 'copied ' .. d)
  end
  plugin = vim.uv.fs_realpath(plugin)
  local data = vim.fn.tempname() .. ' da ta'
  vim.fn.mkdir(data, 'p')
  vim.env.XDG_DATA_HOME = data
  local a, file = make_repo('migsp')
  local old = stdpath_dir(a)
  assert.truthy(old:find(' ', 1, true), 'the old dir has a space')
  write_absolute_review(old, { { id = 'old1', filename = file, lnum = 2 } })
  cd(a)
  vim.opt.rtp:prepend(plugin)
  local ok, calls = pcall(capture_notify, function()
    restart()
    local _, store = mods()
    store.all()
  end)
  -- back to this checkout's modules, outside the project
  vim.opt.rtp:remove(plugin)
  cd(original_cwd)
  restart({ storage_file = test_helper.storage_file })
  assert.truthy(ok, tostring(calls))
  local moved = mentioning(calls, 'is now kept in ' .. repo_dir(a))
  assert.length(moved, 1, 'one notice')
  local command = 'nvim --clean -l ' .. vim.fn.shellescape(plugin .. '/scripts/qfr.lua') .. ' adopt '
    .. vim.fn.shellescape(old)
  assert.truthy(moved[1].msg:find('  ' .. command .. '  ', 1, true), 'both paths quoted: ' .. moved[1].msg)
  -- and a shell run from the project accepts the command as given
  local r = vim.system({ 'sh', '-c', command }, { cwd = a, env = { XDG_DATA_HOME = data }, text = true }):wait()
  assert.equals(r.code, 0, 'the command adopts: ' .. tostring(r.stderr))
  assert.truthy(r.stderr:find('Adopted', 1, true), 'reported: ' .. tostring(r.stderr))
end)

storage_test('adopting into a marker-only in-repo dir works and keeps the markers', function()
  local plain, file = make_plain('mkad')
  cd(plain)
  restart()
  note(file, 'from plain')
  local old = stdpath_dir(plain)
  local a = make_repo('mkdst')
  local dir = repo_dir(a)
  vim.fn.mkdir(dir .. '/events', 'p')
  vim.fn.writefile({ '*.jsonl merge=union', '# mine' }, dir .. '/events/.gitattributes')
  local attrs = read_bytes(dir .. '/events/.gitattributes')
  cd(a)
  restart()
  local ok, res = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  assert.equals(read_bytes(dir .. '/events/.gitattributes'), attrs, 'the marker is intact')
  local _, store = mods()
  assert.length(store.all(), 1, 'the comment came over')
  assert.length(temps_under(dir), 0, 'no temp left')
end)

storage_test('adopt undoes its moves when the journal cannot be moved in', function()
  local plain, file = make_plain('undo')
  cd(plain)
  restart()
  note(file, 'from plain')
  local old = stdpath_dir(plain)
  local a = make_repo('undodst')
  local dir = repo_dir(a)
  -- An in-repo review holding the marker and an empty journal (a header only)
  local log = require('review.log')
  vim.fn.mkdir(dir .. '/events', 'p')
  vim.fn.writefile({ '*.jsonl merge=union', '# mine' }, dir .. '/events/.gitattributes')
  vim.fn.writefile({ vim.json.encode(log.segment_header(log.new_journal_id(), 1)) }, dir .. '/events/000001.jsonl')
  local before = tree(dir .. '/events')
  cd(a)
  restart()
  local real_rename = vim.uv.fs_rename
  local staging
  vim.uv.fs_rename = function(from, to, ...)
    if to == dir .. '/events' and from:match('events%.adopt%-') then
      staging = from
      return nil, 'EIO: simulated'
    end
    return real_rename(from, to, ...)
  end
  local ok, aok, res = pcall(adopt_review, old)
  vim.uv.fs_rename = real_rename
  if not ok then error(aok, 0) end
  assert.falsy(aok, 'not adopted')
  assert.truthy(staging, 'the move into place was attempted')
  assert.equals(res, 'Could not move ' .. staging .. ' to ' .. dir .. '/events: EIO: simulated', 'the reason')
  assert.truthy(vim.deep_equal(tree(dir .. '/events'), before), 'the marker and events/ are back, byte for byte')
  assert.length(temps_under(dir), 0, 'no staging or aside dir left')
end)

storage_test('adopting from a marker-only dir is refused', function()
  local a = make_repo('mkonly')
  local src = repo_dir(a)
  vim.fn.mkdir(src .. '/events', 'p')
  vim.fn.writefile({ '*.jsonl merge=union' }, src .. '/events/.gitattributes')
  local plain = make_plain('mkto')
  cd(plain)
  restart()
  local ok, reason = adopt_review(src)
  assert.falsy(ok, 'not adopted: ' .. tostring(reason))
end)

-- A repo `name` whose in-repo review holds one comment, written through
-- Neovim; returns its root and its review dir
local function repo_with_comment(name)
  local a, file = make_repo(name)
  cd(a)
  restart()
  note(file, 'from ' .. name)
  return a, repo_dir(a)
end

-- Adopt `src` into a new, empty repo; returns ok, the segment count or the
-- reason, and the store
local function adopt_into_new_repo(src, name)
  local b = make_repo(name)
  cd(b)
  restart()
  local _, store = mods()
  local ok, res = adopt_review(src)
  return ok, res, store
end

local function assert_no_flat_locks(src)
  assert.equals(vim.uv.fs_stat(src .. '/journal.lock'), nil, 'no journal.lock outside local/')
  assert.equals(vim.uv.fs_stat(src .. '/lock'), nil, 'no lock outside local/')
end

storage_test('adopt from an in-repo source locks it under local/', function()
  local _, src = repo_with_comment('irsrc')
  local ok, reason, store = adopt_into_new_repo(src, 'irdst')
  assert.truthy(ok, 'adopted: ' .. tostring(reason))
  local all = store.all()
  assert.length(all, 1, 'the comment is adopted')
  assert.equals(all[1].body, 'from irsrc', 'the comment')
  assert_no_flat_locks(src)
end)

storage_test('adopt from a fresh clone adds nothing to its git status', function()
  local a, src = repo_with_comment('fcsrc')
  git(a, 'add', '-A')
  git(a, 'commit', '-q', '-m', 'review')
  local clone = vim.fn.tempname() .. '-fcclone'
  git(a, 'clone', '-q', a, clone)
  clone = vim.uv.fs_realpath(clone)
  src = repo_dir(clone)
  assert.truthy(vim.uv.fs_stat(src .. '/events/.gitattributes'), 'the clone has the marker file')
  assert.equals(vim.uv.fs_stat(src .. '/local'), nil, 'the clone has no local/')
  assert.equals(git(clone, 'status', '--porcelain'), '', 'the clone starts clean')
  local ok, reason, store = adopt_into_new_repo(src, 'fcdst')
  assert.truthy(ok, 'adopted: ' .. tostring(reason))
  local all = store.all()
  assert.length(all, 1, 'the comment is adopted')
  assert.equals(all[1].body, 'from fcsrc', 'the comment')
  assert_no_flat_locks(src)
  assert.equals(read_bytes(src .. '/local/.gitignore'), '*\n', 'local/ is git-ignored')
  assert.equals(git(clone, 'status', '--porcelain'), '', 'git status in the clone lists nothing new')
end)

-- A child Neovim holding the lock of the in-repo review at `src` (its
-- local/journal.lock and local/lock) for 30 s, ready once this returns
local holder_script = vim.fn.tempname() .. '-adopt-holder.lua'
vim.fn.writefile({
  'local rtp, flock, lockdir = arg[1], arg[2], arg[3]',
  'vim.opt.rtp:prepend(rtp)',
  'local lock = require("review.store.lock")',
  'lock.with_lock({ flock = flock, lock = lockdir }, function()',
  '  io.stdout:write("ready\\n")',
  '  io.stdout:flush()',
  '  vim.uv.sleep(30000)',
  'end)',
}, holder_script)

storage_test('adopt from a locked in-repo source times out and adopts nothing', function()
  local _, src = repo_with_comment('lksrc')
  local ready = false
  local child = vim.system({ vim.v.progpath, '--clean', '-l', holder_script, test_helper.root,
    src .. '/local/journal.lock', src .. '/local/lock' }, {
    stdout = function(_, data)
      if data and data:find('ready') then ready = true end
    end,
  })
  local ok, reason, store
  local run_ok, err = pcall(function()
    assert.truthy(vim.wait(10000, function() return ready end, 10), 'the child took the lock')
    ok, reason, store = adopt_into_new_repo(src, 'lkdst')
  end)
  child:kill(9)
  child:wait()
  if not run_ok then error(err, 0) end
  assert.falsy(ok, 'not adopted')
  assert.truthy(tostring(reason):find('Timed out waiting for the lock ' .. src .. '/local/', 1, true),
    'the lock-timeout reason: ' .. tostring(reason))
  assert.length(store.all(), 0, 'the current project has no comments')
  assert.falsy(require('review.store.location').has_review(
    require('review.store.location').resolve()), 'and no review')
end)

-- Comments added from the editor (add_comment): which
-- files may be commented on in a repo

-- Comment on `file` from the editor with `body` as the text, or with no
-- text and the float failing the test when it opens (`body` nil); returns
-- the warnings shown
local function comment_in_editor(file, body)
  local compose = require('review.compose')
  local original_open = compose.open
  if body == nil then
    compose.open = function() error('the float was opened', 0) end
  end
  local buf
  local calls
  local ok, err = pcall(function()
    vim.cmd('edit ' .. vim.fn.fnameescape(file))
    buf = vim.api.nvim_get_current_buf()
    vim.fn.cursor(2, 1)
    calls = capture_notify(function() qf.add_comment('NOTE', nil, body) end)
  end)
  compose.open = original_open
  if buf then vim.cmd('bwipeout! ' .. buf) end
  if not ok then error(err, 0) end
  return calls
end

-- The snapshot files in the storage dir `dir`
local function snapshot_files(dir)
  return vim.fn.glob(dir .. '/snapshots/*', true, true)
end

storage_test('a committed file, an untracked one git does not ignore, and one under a symlinked root are commentable', function()
  local a, file = make_repo('trk')
  local untracked = a .. '/untracked.txt'
  vim.fn.writefile({ 'u1', 'u2', 'u3' }, untracked)
  git(a, 'add', file)
  git(a, 'commit', '-m', 'init')
  cd(a)
  restart()
  local _, store = mods()

  local calls = comment_in_editor(file, 'on tracked')
  assert.length(calls, 0, 'no warning for a committed file')
  assert.length(snapshot_files(repo_dir(a)), 1, 'its snapshot')
  calls = comment_in_editor(untracked, 'on untracked')
  assert.length(calls, 0, 'no warning for an untracked file')
  assert.length(snapshot_files(repo_dir(a)), 2, 'its snapshot too')
  assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'add'), 2, 'both are added')
  assert.length(store.all(), 2, 'both are in the review')

  -- The same repo entered through a symlink
  local link = vim.fn.tempname() .. '-link'
  assert.truthy(vim.uv.fs_symlink(a, link), 'symlink made')
  cd(link)
  restart()
  assert.equals(require('review.store').root(), a, 'the root is the real path')
  calls = comment_in_editor(link .. '/trk.txt', 'through the link')
  assert.length(calls, 0, 'no warning through a symlinked root')
  assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'add'), 3, 'the third is added')
  vim.uv.fs_unlink(link)
end)

storage_test('outside git a file is commentable even when a parent .gitignore lists it', function()
  local data = fresh_data()
  local parent = vim.fn.tempname() .. '-parent'
  vim.fn.mkdir(parent .. '/proj', 'p')
  parent = vim.uv.fs_realpath(parent)
  vim.fn.writefile({ 'secret.txt', 'proj/' }, parent .. '/.gitignore')
  local file = parent .. '/proj/secret.txt'
  vim.fn.writefile({ 'line 1', 'line 2', 'line 3' }, file)
  cd(parent .. '/proj')
  restart()
  local _, store = mods()
  assert.falsy(require('review.store.location').resolve().in_repo, 'not in a repo')
  local calls = comment_in_editor(file, 'outside git')
  assert.length(calls, 0, 'no warning')
  assert.length(store.all(), 1, 'added')
  assert.length(snapshot_files(store.dir()), 1, 'with its snapshot')
  assert.truthy(store.dir():find(data, 1, true), 'in the stdpath dir')
end)

-- A review in the repo refuses comments on files git ignores, and on files
-- outside the repo

local SNAPSHOT_NOTE = ', and its snapshot would be committed in .review/snapshots'

-- A repo whose .gitignore lists `ignores`, with a committed file named after
-- `name`, and one comment on it; returns the root
local function ignoring_repo(name, ignores)
  local a, file = make_repo(name)
  vim.fn.writefile(ignores, a .. '/.gitignore')
  git(a, 'add', '.gitignore', file)
  git(a, 'commit', '-m', 'init')
  cd(a)
  restart()
  assert.length(comment_in_editor(file, 'first'), 0, 'the first comment is added')
  return a
end

local function review_state(a)
  return {
    snapshots = snapshot_files(repo_dir(a)),
    adds = #test_helper.log_ops(repo_dir(a) .. '/events', 'add'),
  }
end

storage_test('a file git ignores is refused before the float, from the editor and the API', function()
  local a = ignoring_repo('ign', { '.env', 'build/' })
  local before = review_state(a)
  assert.equals(before.adds, 1, 'one comment so far')
  vim.fn.mkdir(a .. '/build', 'p')
  vim.fn.writefile({ 'SECRET=1', 'two', 'three' }, a .. '/.env')
  vim.fn.writefile({ 'o1', 'o2', 'o3' }, a .. '/build/out.txt')

  for _, rel in ipairs({ '.env', 'build/out.txt' }) do
    local calls = comment_in_editor(a .. '/' .. rel, nil)
    assert.length(calls, 1, 'one warning for ' .. rel)
    assert.equals(calls[1].level, vim.log.levels.WARN, 'a warning')
    assert.equals(calls[1].msg, 'review: not adding a comment on ' .. rel .. ': git ignores it' .. SNAPSHOT_NOTE,
      'the message for ' .. rel)
  end
  assert.truthy(vim.deep_equal(review_state(a), before), 'snapshots and events unchanged')

  local _, store = mods()
  local added, why = store.add({ filename = a .. '/.env', lnum = 1, kind = 'note', body = 'x' })
  assert.falsy(added, 'the API refuses')
  assert.equals(why, 'review: not adding a comment on .env: git ignores it' .. SNAPSHOT_NOTE, 'with the same message')
  assert.truthy(vim.deep_equal(review_state(a), before), 'nothing written by the API')
end)

storage_test('a file ignored by the global excludes is refused', function()
  local conf = vim.fn.tempname() .. '-gitconfig'
  local excludes = vim.fn.tempname() .. '-excludes'
  vim.fn.writefile({ 'secret.txt' }, excludes)
  vim.fn.writefile({ '[core]', '  excludesFile = ' .. excludes }, conf)
  local original = vim.env.GIT_CONFIG_GLOBAL
  vim.env.GIT_CONFIG_GLOBAL = conf
  local ok, err = pcall(function()
    local a = ignoring_repo('glob', { 'unused' })
    local _, store = mods()
    local before = review_state(a)
    vim.fn.writefile({ 's' }, a .. '/secret.txt')
    local added, why = store.add({ filename = a .. '/secret.txt', lnum = 1, kind = 'note', body = 'x' })
    assert.falsy(added, 'refused')
    assert.equals(why, 'review: not adding a comment on secret.txt: git ignores it' .. SNAPSHOT_NOTE)
    assert.truthy(vim.deep_equal(review_state(a), before), 'nothing written')
  end)
  vim.env.GIT_CONFIG_GLOBAL = original
  if not ok then error(err, 0) end
end)

storage_test('a file outside the repo is commented in its parent\'s local review, the Git review unchanged', function()
  local a = ignoring_repo('out', { 'unused' })
  local before = review_state(a)
  local parent, outside = make_plain('elsewhere')
  local calls = comment_in_editor(outside, 'outside')
  assert.length(calls, 0, 'no warning')
  assert.truthy(vim.deep_equal(review_state(a), before), 'the Git review is unchanged')
  local dir = stdpath_dir(parent)
  assert.equals(saved(dir .. '/events')[1].body, 'outside', 'the comment is in the parent\'s journal')
  assert.length(snapshot_files(dir), 1, 'and its snapshot')
end)

storage_test('when git cannot check, the comment is refused with git\'s error', function()
  local a = ignoring_repo('fail', { 'unused' })
  local before = review_state(a)
  local original = vim.system
  vim.system = function(cmd, opts)
    if vim.tbl_contains(cmd, 'check-ignore') then
      return { wait = function() return { code = 128, signal = 0, stdout = '', stderr = 'fatal: boom\n' } end }
    end
    return original(cmd, opts)
  end
  local ok, err = pcall(function()
    local calls = comment_in_editor(a .. '/fail.txt', nil)
    assert.length(calls, 1, 'one warning')
    assert.equals(calls[1].msg, 'review: not adding a comment on fail.txt: git could not check it: fatal: boom',
      'the message')
  end)
  vim.system = original
  if not ok then error(err, 0) end
  assert.truthy(vim.deep_equal(review_state(a), before), 'nothing written')
end)

-- A file's review is its git worktree's, wherever Neovim was started (see
-- scope.lua)

-- The comments `qfr.lua export` prints in `dir`
local function cli_export(dir)
  local r = vim.system({ vim.v.progpath, '--clean', '-l', test_helper.root .. '/scripts/qfr.lua', 'export' },
    { cwd = dir, env = { XDG_DATA_HOME = vim.env.XDG_DATA_HOME }, text = true }):wait()
  assert.equals(r.code, 0, 'export exits 0: ' .. tostring(r.stderr))
  return vim.json.decode(r.stdout)
end

local function bodies(list)
  local out = {}
  for _, c in ipairs(list) do table.insert(out, c.body) end
  return table.concat(out, ',')
end

-- Run fn with compose.open replaced by one that keeps the targets it is
-- given (the floats never open); returns the targets
local function capturing_floats(fn)
  local compose = require('review.compose')
  local original = compose.open
  local targets = {}
  compose.open = function(target) table.insert(targets, target) end
  local ok, err = pcall(fn, targets)
  compose.open = original
  if not ok then error(err, 0) end
  return targets
end

-- Edit `file` in the current window and put the cursor on line 2
local function open_at_2(file)
  vim.cmd('edit ' .. vim.fn.fnameescape(file))
  vim.fn.cursor(2, 1)
  return vim.api.nvim_get_current_buf()
end

storage_test('two worktrees shown side by side each keep their own comment, sign and snapshot', function()
  local a, file_a = make_repo('wta')
  local b, file_b = make_repo('wtb')
  cd(b)
  restart()
  local _, store = mods()
  local buf_a = open_at_2(file_a)
  local win_a = vim.api.nvim_get_current_win()
  vim.cmd('vsplit')
  local buf_b = open_at_2(file_b)
  local win_b = vim.api.nvim_get_current_win()
  local ok, err = pcall(function()
    assert.equals(store.events_dir(), repo_dir(b) .. '/events', 'the cwd is in B')
    vim.api.nvim_set_current_win(win_a)
    assert.length(capture_notify(function() qf.add_comment('NOTE', nil, 'in A') end), 0, 'no warning for A')
    vim.api.nvim_set_current_win(win_b)
    assert.length(capture_notify(function() qf.add_comment('NOTE', nil, 'in B') end), 0, 'no warning for B')

    local on_a, on_b = saved(repo_dir(a) .. '/events'), saved(repo_dir(b) .. '/events')
    assert.equals(bodies(on_a), 'in A', 'A holds its own comment')
    assert.equals(bodies(on_b), 'in B', 'B holds its own comment')
    assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'add'), 1, 'one event in A')
    assert.length(test_helper.log_ops(repo_dir(b) .. '/events', 'add'), 1, 'one event in B')
    assert.equals(on_a[1].anchor.sha, vim.fn.fnamemodify(snapshot_files(repo_dir(a))[1], ':t'), 'its snapshot in A')
    assert.length(snapshot_files(repo_dir(a)), 1, 'one snapshot in A')
    assert.length(snapshot_files(repo_dir(b)), 1, 'one snapshot in B')
    assert.equals(on_a[1].filename, 'wta.txt', 'logged relative to A\'s root')
    assert.truthy(extmarks(buf_a) > 0, 'A shows its sign')
    assert.truthy(extmarks(buf_b) > 0, 'B shows its sign')
    assert.length(store.all(), 1, 'the cwd\'s review is B\'s alone')
    assert.equals(bodies(cli_export(a)), 'in A', 'export from A')
    assert.equals(bodies(cli_export(b)), 'in B', 'export from B')

    -- The cwd moves away: each file keeps the sign of its own review
    cd(make_plain('wtp'))
    assert.truthy(extmarks(buf_a) > 0, 'A keeps its sign after :cd')
    assert.truthy(extmarks(buf_b) > 0, 'B keeps its sign after :cd')
    assert.length(store.all(), 0, 'the cwd\'s own review is empty')
  end)
  vim.cmd('only')
  pcall(vim.cmd, 'bwipeout! ' .. buf_a)
  pcall(vim.cmd, 'bwipeout! ' .. buf_b)
  if not ok then error(err, 0) end
end)

storage_test('a worktree store records the process\'s own pid in the lock it takes', function()
  local a, file_a = make_repo('pda')
  cd(make_plain('pdp'))
  restart()
  local lock = require('review.store.lock')
  local original = lock.with_lock
  local seen = {}
  lock.with_lock = function(loc, fn, ...)
    local inner = fn
    if loc.lock:sub(1, #repo_dir(a)) == repo_dir(a) then
      inner = function(...)
        local f = io.open(loc.lock .. '/pid')
        if f then
          table.insert(seen, f:read('*a'))
          f:close()
        end
        return fn(...)
      end
    end
    return original(loc, inner, ...)
  end
  local buf
  local ok, err = pcall(function()
    buf = open_at_2(file_a)
    assert.length(capture_notify(function() qf.add_comment('NOTE', nil, 'in A') end), 0, 'no warning')
    assert.truthy(#seen > 0, 'the worktree\'s lock was held while it wrote')
    for _, line in ipairs(seen) do
      assert.equals(line, vim.uv.os_getpid() .. '\n', 'the lock names the real pid')
    end
    assert.equals(require('review.scope').for_file(file_a).store.services.pid(), vim.uv.os_getpid(),
      'the store\'s pid')
  end)
  lock.with_lock = original
  pcall(vim.cmd, 'bwipeout! ' .. (buf or -1))
  if not ok then error(err, 0) end
end)

storage_test('an acwrite buffer of another worktree\'s file comments and draws its sign in its own review', function()
  local a, file_a = make_repo('acw')
  local b = make_repo('acx')
  cd(b)
  restart()
  local _, store = mods()
  local buf
  local ok, err = pcall(function()
    buf = open_at_2(file_a)
    vim.bo[buf].buftype = 'acwrite'
    assert.length(capture_notify(function() qf.add_comment('NOTE', nil, 'in A') end), 0, 'no warning')
    assert.equals(bodies(saved(repo_dir(a) .. '/events')), 'in A', 'the comment is in A\'s journal')
    assert.length(store.all(), 0, 'the cwd\'s review is empty')
    assert.truthy(extmarks(buf) > 0, 'A\'s sign shows in the buffer')
  end)
  pcall(vim.cmd, 'bwipeout! ' .. (buf or -1))
  if not ok then error(err, 0) end
end)

storage_test('a comment float opened in one worktree saves there after another is entered', function()
  local a, file_a = make_repo('dfa')
  local b, file_b = make_repo('dfb')
  cd(b)
  restart()
  local buf_a, buf_b
  local ok, err = pcall(function()
    buf_a = open_at_2(file_a)
    qf.add_comment('NOTE', nil, 'first in A')
    buf_b = open_at_2(file_b)
    qf.add_comment('NOTE', nil, 'first in B')
    local journal_b = repo_dir(b) .. '/events/000001.jsonl'
    local before_b = read_bytes(journal_b)
    local snapshots_b = snapshot_files(repo_dir(b))

    local targets = capturing_floats(function()
      vim.api.nvim_set_current_buf(buf_a)
      vim.fn.cursor(2, 1)
      qf.edit_comment()
      qf.add_comment('ISSUE')
      -- Enter B before either float saves
      vim.api.nvim_set_current_buf(buf_b)
    end)
    assert.length(targets, 2, 'the editor and the new-comment float opened')
    local compose = require('review.compose')
    assert.truthy(compose.submit(targets[1], 'edited in A', targets[1].kind), 'the editor saved')
    assert.truthy(compose.submit(targets[2], 'second in A', targets[2].kind), 'the new comment saved')

    assert.equals(bodies(saved(repo_dir(a) .. '/events')), 'edited in A,second in A', 'A has both')
    assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'update'), 1, 'the edit event is in A')
    assert.equals(read_bytes(journal_b), before_b, 'B\'s journal is untouched')
    assert.truthy(vim.deep_equal(snapshot_files(repo_dir(b)), snapshots_b), 'so are B\'s snapshots')
    assert.equals(bodies(saved(repo_dir(b) .. '/events')), 'first in B', 'B holds only its own')
  end)
  vim.cmd('only')
  for _, buf in ipairs({ buf_a or -1, buf_b or -1 }) do pcall(vim.cmd, 'bwipeout! ' .. buf) end
  if not ok then error(err, 0) end
end)

storage_test('a symlinked parent opens the same local review by real path from another cwd; same-named folders differ', function()
  local parent, file = make_plain('lnk')
  local link = vim.fn.tempname() .. '-link'
  assert.truthy(vim.uv.fs_symlink(parent, link), 'symlink made')
  local other = make_plain('lnkcwd')
  cd(other)
  restart()
  local scope = require('review.scope')
  local _, store = mods()
  local buf, buf2
  local ok, err = pcall(function()
    buf = open_at_2(link .. '/lnk.txt')
    assert.length(capture_notify(function() qf.add_comment('NOTE', nil, 'via link') end), 0, 'no warning')
    assert.equals(bodies(saved(stdpath_dir(parent) .. '/events')), 'via link', 'in the real parent\'s review')
    vim.cmd('bwipeout! ' .. buf)
    buf = nil

    local elsewhere = make_plain('lnkcwd2')
    cd(elsewhere)
    restart()
    scope = require('review.scope')
    _, store = mods()
    buf2 = open_at_2(file)
    assert.truthy(extmarks(buf2) > 0, 'the sign is there')
    local sc = scope.for_file(file)
    assert.equals(bodies(scope.run(sc, store.all)), 'via link', 'the comment is there')
    assert.equals(bodies(cli_export(parent)), 'via link', 'export from the real parent')

    -- Two folders with the same basename keep separate reviews
    local one = vim.fn.tempname() .. '-one/shared'
    local two = vim.fn.tempname() .. '-two/shared'
    vim.fn.mkdir(one, 'p')
    vim.fn.mkdir(two, 'p')
    one, two = vim.uv.fs_realpath(one), vim.uv.fs_realpath(two)
    vim.fn.writefile({ 'l1', 'l2', 'l3' }, one .. '/f.txt')
    vim.fn.writefile({ 'l1', 'l2', 'l3' }, two .. '/f.txt')
    assert.length(capture_notify(function()
      vim.cmd('bwipeout! ' .. buf2)
      buf2 = open_at_2(one .. '/f.txt')
      qf.add_comment('NOTE', nil, 'in one')
      vim.cmd('bwipeout! ' .. buf2)
      buf2 = open_at_2(two .. '/f.txt')
      qf.add_comment('NOTE', nil, 'in two')
    end), 0, 'no warning')
    assert.truthy(stdpath_dir(one) ~= stdpath_dir(two), 'different storage dirs')
    assert.equals(bodies(saved(stdpath_dir(one) .. '/events')), 'in one', 'one\'s review')
    assert.equals(bodies(saved(stdpath_dir(two) .. '/events')), 'in two', 'two\'s review')
  end)
  vim.cmd('only')
  for _, b in ipairs({ buf or -1, buf2 or -1 }) do pcall(vim.cmd, 'bwipeout! ' .. b) end
  vim.uv.fs_unlink(link)
  if not ok then error(err, 0) end
end)

-- The `op` events of the review at `dir`, none when it has no events yet
local function ops_in(dir, op)
  if not vim.uv.fs_stat(dir .. '/events') then return {} end
  return test_helper.log_ops(dir .. '/events', op)
end

-- A repo A holding one committed file, the cwd in it and the plugin set up;
-- returns A, B (another repo), A's file
local function setup_cwd_in_committed_repo(name)
  local a, file_a = make_repo(name .. 'a')
  local b = make_repo(name .. 'b')
  git(a, 'add', file_a)
  git(a, 'commit', '-m', 'init')
  cd(a)
  restart()
  return a, b, file_a
end

storage_test('a new-comment float opened with the cwd in a worktree saves there after :cd to another', function()
  local a, b, file_a = setup_cwd_in_committed_repo('cwn')
  local buf
  local ok, err = pcall(function()
    buf = open_at_2(file_a)
    local targets = capturing_floats(function() qf.add_comment('ISSUE') end)
    assert.length(targets, 1, 'the new-comment float opened')
    cd(b)
    assert.equals(require('review.store').events_dir(), repo_dir(b) .. '/events', 'the cwd is now in B')
    assert.truthy(require('review.compose').submit(targets[1], 'in A', targets[1].kind), 'the float saved')

    assert.equals(bodies(saved(repo_dir(a) .. '/events')), 'in A', 'A holds the comment')
    assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'add'), 1, 'the add event is in A')
    assert.length(snapshot_files(repo_dir(a)), 1, 'its snapshot is in A')
    assert.length(ops_in(repo_dir(b), 'add'), 0, 'no add event in B')
    assert.length(snapshot_files(repo_dir(b)), 0, 'no snapshot in B')
    assert.equals(bodies(cli_export(a)), 'in A', 'export from A')
  end)
  vim.cmd('only')
  pcall(vim.cmd, 'bwipeout! ' .. (buf or -1))
  if not ok then error(err, 0) end
end)

storage_test('a comment editor opened with the cwd in a worktree saves there after :cd to another', function()
  local a, b, file_a = setup_cwd_in_committed_repo('cwe')
  local buf
  local ok, err = pcall(function()
    buf = open_at_2(file_a)
    qf.add_comment('NOTE', nil, 'first')
    local targets = capturing_floats(function() qf.edit_comment() end)
    assert.length(targets, 1, 'the editor opened')
    cd(b)
    assert.equals(require('review.store').events_dir(), repo_dir(b) .. '/events', 'the cwd is now in B')
    assert.truthy(require('review.compose').submit(targets[1], 'edited', targets[1].kind), 'the editor saved')

    assert.equals(bodies(saved(repo_dir(a) .. '/events')), 'edited', 'A holds the edit')
    assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'update'), 1, 'the edit event is in A')
    assert.length(ops_in(repo_dir(b), 'update'), 0, 'no edit event in B')
    assert.length(ops_in(repo_dir(b), 'add'), 0, 'no add event in B')
    assert.length(snapshot_files(repo_dir(b)), 0, 'no snapshot in B')
  end)
  vim.cmd('only')
  pcall(vim.cmd, 'bwipeout! ' .. (buf or -1))
  if not ok then error(err, 0) end
end)

-- The editor floats open now: their buffers, in window order
local function editor_floats()
  local out = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.api.nvim_win_get_config(win).relative ~= '' and vim.api.nvim_buf_get_name(buf):match('^review://edit/') then
      table.insert(out, { win = win, buf = buf })
    end
  end
  return out
end

storage_test('editing a shared comment id from another worktree opens its own float and saves in that review', function()
  local a, file_a = make_repo('fla')
  cd(make_plain('flp'))
  restart()
  local buf_a, buf_b
  local ok, err = pcall(function()
    -- A holds a comment, committed: a second worktree has the same one, same id
    buf_a = open_at_2(file_a)
    assert.length(capture_notify(function() qf.add_comment('NOTE', nil, 'shared') end), 0, 'no warning')
    git(a, 'add', '-A')
    git(a, 'commit', '-m', 'init')
    local b = vim.fn.tempname() .. '-flb'
    git(a, 'worktree', 'add', '-q', b, '-b', 'other')
    b = vim.uv.fs_realpath(b)
    local file_b = b .. '/fla.txt'
    local id = saved(repo_dir(a) .. '/events')[1].id
    assert.equals(saved(repo_dir(b) .. '/events')[1].id, id, 'B holds the same id')

    -- A's editor float is open; B's window is another
    local win_a = vim.api.nvim_get_current_win()
    vim.cmd('vsplit')
    buf_b = open_at_2(file_b)
    local win_b = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(win_a)
    qf.edit_comment()
    local float_a = vim.api.nvim_get_current_win()
    assert.length(editor_floats(), 1, 'A\'s editor is open')

    vim.api.nvim_set_current_win(win_b)
    qf.edit_comment()
    local floats = editor_floats()
    assert.length(floats, 2, 'B\'s edit opened a float of its own')
    assert.truthy(vim.api.nvim_get_current_win() ~= float_a, 'B\'s edit did not land in A\'s float')
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'edited in B' })
    vim.cmd('write')

    assert.equals(bodies(saved(repo_dir(b) .. '/events')), 'edited in B', 'B holds the edit')
    assert.length(ops_in(repo_dir(b), 'update'), 1, 'the edit event is in B')
    assert.equals(bodies(saved(repo_dir(a) .. '/events')), 'shared', 'A is unchanged')
    assert.length(ops_in(repo_dir(a), 'update'), 0, 'no edit event in A')
  end)
  for _, float in ipairs(editor_floats()) do pcall(vim.api.nvim_win_close, float.win, true) end
  vim.cmd('only')
  for _, buf in ipairs({ buf_a or -1, buf_b or -1 }) do pcall(vim.cmd, 'bwipeout! ' .. buf) end
  if not ok then error(err, 0) end
end)

storage_test('a comment float opened before :cd into its worktree saves into the cwd store and draws its sign at once', function()
  local a, file_a = make_repo('cda')
  cd(make_plain('cdp'))
  restart()
  local buf
  local ok, err = pcall(function()
    buf = open_at_2(file_a)
    local targets = capturing_floats(function() qf.add_comment('NOTE') end)
    assert.length(targets, 1, 'the new-comment float opened')
    assert.equals(extmarks(buf), 0, 'no sign yet')
    cd(a)
    assert.equals(require('review.store').events_dir(), repo_dir(a) .. '/events', 'the cwd is now in A')
    assert.truthy(require('review.compose').submit(targets[1], 'after cd', targets[1].kind), 'the float saved')

    assert.equals(bodies(saved(repo_dir(a) .. '/events')), 'after cd', 'A holds the comment')
    assert.truthy(extmarks(buf) > 0, 'the sign shows at once')
    assert.equals(bodies(require('review.store.view').comments()), 'after cd', 'the cwd store has it without a sync')
  end)
  vim.cmd('only')
  pcall(vim.cmd, 'bwipeout! ' .. (buf or -1))
  if not ok then error(err, 0) end
end)

storage_test('a buffer named by a URL is the cwd\'s, and git is not asked about it', function()
  local a = make_repo('url')
  cd(a)
  restart()
  local utils = require('review.utils')
  local original = utils.git_toplevel
  local asked = {}
  utils.git_toplevel = function(dir, ...)
    table.insert(asked, dir)
    return original(dir, ...)
  end
  local ok, err = pcall(function()
    local scope = require('review.scope')
    assert.equals(scope.for_file('oil:///tmp/some/dir/'), scope.cwd, 'the cwd\'s scope')
    assert.length(asked, 0, 'git was not asked')
  end)
  utils.git_toplevel = original
  if not ok then error(err, 0) end
end)

storage_test('saving a changed file re-anchors its comments in its own review, not the current one\'s', function()
  local a, file_a = make_repo('sva')
  local b, file_b = make_repo('svb')
  cd(b)
  restart()
  local buf_a, buf_b
  local ok, err = pcall(function()
    buf_a = open_at_2(file_a)
    qf.add_comment('NOTE', nil, 'in A')
    buf_b = open_at_2(file_b)
    qf.add_comment('NOTE', nil, 'in B')
    local journal_b = repo_dir(b) .. '/events/000001.jsonl'
    local before_b = read_bytes(journal_b)
    local snapshots_b = snapshot_files(repo_dir(b))
    assert.length(snapshot_files(repo_dir(a)), 1, 'A starts with one snapshot')

    -- A's comment moves down a line; its buffer is written with B current
    vim.api.nvim_buf_set_lines(buf_a, 0, 0, false, { 'new first line' })
    vim.api.nvim_buf_call(buf_a, function() vim.cmd('noautocmd silent write') end)
    vim.api.nvim_set_current_buf(buf_b)
    vim.api.nvim_exec_autocmds('BufWritePost', { buffer = buf_a })

    local updates = test_helper.log_ops(repo_dir(a) .. '/events', 'update')
    assert.length(updates, 1, 'one update in A')
    assert.equals(updates[1].set.anchor.lnum, 3, 'the anchor moved down')
    assert.length(snapshot_files(repo_dir(a)), 2, 'the saved content is a new snapshot in A')
    assert.equals(read_bytes(journal_b), before_b, 'B\'s journal is untouched')
    assert.truthy(vim.deep_equal(snapshot_files(repo_dir(b)), snapshots_b), 'so are B\'s snapshots')
  end)
  vim.cmd('only')
  for _, buf in ipairs({ buf_a or -1, buf_b or -1 }) do pcall(vim.cmd, 'bwipeout! ' .. buf) end
  if not ok then error(err, 0) end
end)

storage_test('a git-ignored file is refused from outside its worktree, writing nothing', function()
  local a, file = make_repo('ogn')
  vim.fn.writefile({ '.env' }, a .. '/.gitignore')
  git(a, 'add', '.gitignore', file)
  git(a, 'commit', '-m', 'init')
  vim.fn.writefile({ 'SECRET=1', 'two', 'three' }, a .. '/.env')
  local plain = make_plain('ogp')
  cd(plain)
  restart()
  local calls = comment_in_editor(a .. '/.env', nil)
  assert.length(calls, 1, 'one warning')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'a warning')
  assert.equals(calls[1].msg, 'review: not adding a comment on .env: git ignores it' .. SNAPSHOT_NOTE, 'the message')
  assert.falsy(vim.uv.fs_stat(repo_dir(a)), 'nothing in the worktree')
  assert.falsy(vim.uv.fs_stat(stdpath_dir(plain)), 'nothing in the launch directory\'s review')
  assert.length(comment_in_editor(file, 'allowed'), 0, 'a file git does not ignore is commentable')
  assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'add'), 1, 'and goes to the worktree')
  assert.falsy(vim.uv.fs_stat(stdpath_dir(plain)), 'still nothing in the launch directory\'s review')
end)

storage_test('when git cannot say which worktree a file is in, nothing is written until it can', function()
  local a, file = make_repo('trn')
  local plain = make_plain('trp')
  cd(plain)
  restart()
  local utils = require('review.utils')
  local original = utils.git_toplevel
  utils.git_toplevel = function() return nil, true, 'timed out' end
  local calls
  local ok, err = pcall(function() calls = comment_in_editor(file, 'while git is down') end)
  utils.git_toplevel = original
  if not ok then error(err, 0) end
  assert.length(calls, 1, 'one warning')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'a warning')
  assert.equals(calls[1].msg,
    'review: could not determine the review for ' .. file .. '; try again when Git responds', 'the message')
  assert.falsy(vim.uv.fs_stat(repo_dir(a)), 'nothing in the worktree')
  assert.falsy(vim.uv.fs_stat(stdpath_dir(plain)), 'nothing in the launch directory\'s review')

  assert.length(comment_in_editor(file, 'once git answers'), 0, 'no warning once git answers')
  assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'add'), 1, 'the add went into the worktree')
  assert.falsy(vim.uv.fs_stat(stdpath_dir(plain)), 'and not the launch directory\'s review')
end)

-- Save and :ReviewReanchor copy no file git ignores (or git cannot check)
-- into the tracked snapshots/

-- A repo with a comment on `.env` (while git did not ignore it, as one from
-- `qfr.lua adopt` or an older version would be), and `.env` ignored now.
-- Returns: the root, the .env path, the events dir
local function repo_with_ignored_comment(name)
  local a, file = make_repo(name)
  local env = a .. '/.env'
  vim.fn.writefile({ 'SECRET=1', 'two', 'three' }, env)
  git(a, 'add', file)
  git(a, 'commit', '-m', 'init')
  cd(a)
  restart()
  assert.length(comment_in_editor(env, 'planted'), 0, 'the comment is added while .env is not ignored')
  vim.fn.writefile({ '.env' }, a .. '/.gitignore')
  return a, env, repo_dir(a) .. '/events'
end

storage_test('save of a file git ignores writes no snapshot and updates no anchor', function()
  local a, env, events = repo_with_ignored_comment('sv')
  local before = review_state(a)
  local anchor = vim.deepcopy(test_helper.saved(events)[1].anchor)
  assert.length(test_helper.log_ops(events, 'update'), 0, 'no update yet')

  vim.cmd('edit ' .. vim.fn.fnameescape(env))
  local buf = vim.api.nvim_get_current_buf()
  local ok, calls = pcall(capture_notify, function()
    vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'new first line' })
    vim.cmd('write')
  end)
  vim.cmd('bwipeout! ' .. buf)
  if not ok then error(calls, 0) end
  assert.length(calls, 0, 'no warning')
  assert.equals(vim.fn.readfile(env)[1], 'new first line', 'the file was saved')
  assert.truthy(vim.deep_equal(review_state(a), before), 'no snapshot written')
  assert.length(test_helper.log_ops(events, 'update'), 0, 'no update event')
  assert.truthy(vim.deep_equal(test_helper.saved(events)[1].anchor, anchor), 'stored anchor unchanged')
end)

storage_test(':ReviewReanchor of an outdated comment in a file git ignores warns and writes no snapshot', function()
  local a, env, events = repo_with_ignored_comment('ra')
  local before = review_state(a)
  local _, store = mods()

  vim.fn.writefile({ 'SECRET=1', 'two rewritten', 'three' }, env)
  vim.cmd('edit! ' .. vim.fn.fnameescape(env))
  local buf = vim.api.nvim_get_current_buf()
  local ok, calls = pcall(function()
    assert.equals(store.pos(store.all()[1]).state, 'outdated', 'the comment is outdated')
    return capture_notify(function()
      vim.fn.cursor(2, 1)
      vim.cmd('ReviewReanchor')
    end)
  end)
  vim.cmd('bwipeout! ' .. buf)
  if not ok then error(calls, 0) end
  assert.length(calls, 1, 'one message')
  assert.equals(calls[1].level, vim.log.levels.WARN, 'a warning')
  assert.equals(calls[1].msg, 'review: not re-anchoring .env: git ignores it' .. SNAPSHOT_NOTE, 'the message')
  assert.truthy(vim.deep_equal(review_state(a), before), 'no snapshot written')
  assert.length(test_helper.log_ops(events, 'update'), 0, 'no update event')
end)

storage_test('save when git cannot check ignores writes no snapshot and updates no anchor', function()
  local a = ignoring_repo('sf', { 'unused' })
  local file = a .. '/sf.txt'
  local events = repo_dir(a) .. '/events'
  local before = review_state(a)
  local anchor = vim.deepcopy(test_helper.saved(events)[1].anchor)
  local original = vim.system
  vim.system = function(cmd, opts)
    if vim.tbl_contains(cmd, 'check-ignore') then
      return { wait = function() return { code = 128, signal = 0, stdout = '', stderr = 'fatal: boom\n' } end }
    end
    return original(cmd, opts)
  end
  local ok, calls = pcall(function()
    vim.cmd('edit ' .. vim.fn.fnameescape(file))
    local buf = vim.api.nvim_get_current_buf()
    local res = capture_notify(function()
      vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'new first line' })
      vim.cmd('write')
    end)
    vim.cmd('bwipeout! ' .. buf)
    return res
  end)
  vim.system = original
  if not ok then error(calls, 0) end
  assert.length(calls, 0, 'no warning')
  assert.truthy(vim.deep_equal(review_state(a), before), 'no snapshot written')
  assert.length(test_helper.log_ops(events, 'update'), 0, 'no update event')
  assert.truthy(vim.deep_equal(test_helper.saved(events)[1].anchor, anchor), 'stored anchor unchanged')
end)

storage_test('save of a tracked file writes its snapshot and updates the anchor', function()
  local a = ignoring_repo('ok', { 'unused' })
  local file = a .. '/ok.txt'
  local events = repo_dir(a) .. '/events'
  vim.cmd('edit ' .. vim.fn.fnameescape(file))
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'new first line' })
  vim.cmd('write')
  vim.cmd('bwipeout! ' .. buf)
  assert.length(snapshot_files(repo_dir(a)), 2, 'a new snapshot')
  assert.length(test_helper.log_ops(events, 'update'), 1, 'one update event')
end)

-- qfr.lua adopt into a repo copies a review whose comments are on files git
-- commits

-- A plain project `name` (not in a repo) whose old review, in stdpath, holds
-- one comment on `<name>.txt` written relative to its root and one on the
-- same file written absolute (as logged before filenames were relative);
-- returns the root and the review's dir
local function plain_review(name)
  local a, file = make_plain(name)
  local old = stdpath_dir(a)
  write_absolute_review(old, {
    { id = 'rel', filename = name .. '.txt', lnum = 1 },
    { id = 'abs', filename = file, lnum = 2 },
  })
  return a, old
end

storage_test('qfr.lua adopt into a repo copies comments on committable files, at the new root', function()
  local _, old = plain_review('cfa')
  local b = make_repo('cfb')
  vim.fn.writefile({ 'u1', 'u2', 'u3' }, b .. '/cfa.txt')
  cd(b)
  restart()
  local _, store = mods()
  local ok, res = adopt_review(old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  local all = by_id(store.all())
  assert.length(store.all(), 2, 'both comments are adopted')
  assert.equals(all.rel.filename, b .. '/cfa.txt', 'the relative one, at the new root')
  assert.equals(all.abs.filename, b .. '/cfa.txt', 'the absolute one, remapped to the new root')
  assert.length(test_helper.log_ops(repo_dir(b) .. '/events', 'add'), 2, 'both adds are in the repo journal')
  assert.length(rebases_in(repo_dir(b)), 1, 'one rebase event')
end)

-- qfr.lua adopt into a repo refuses a review with a comment on a file git
-- ignores or outside the repo

local ADOPT_NOTE = ' would be committed in .review/snapshots'

-- A plain project `name` with a `.env` and one comment on it written from
-- the editor, then one more on its own file; returns the root, the review's
-- dir and its store
local function plain_env_review(name)
  local a, file = make_plain(name)
  vim.fn.writefile({ 'SECRET_TOKEN=hunter2', 'two', 'three' }, a .. '/.env')
  cd(a)
  restart()
  local _, store = mods()
  assert.length(comment_in_editor(a .. '/.env', 'secret'), 0, 'the .env comment is added')
  comment_in_editor(file, 'fine')
  return a, store.dir(), store
end

-- The segments and snapshots under the review dir `dir`, by path, with their
-- bytes (its lock files are not part of the review)
local function review_bytes(dir)
  local out = {}
  for rel, bytes in pairs(tree(dir)) do
    if rel:match('^events/') or rel:match('^snapshots/') then out[rel] = bytes end
  end
  return out
end

-- Adopt `old` into a new repo that ignores `.env`; returns ok, the reason,
-- the repo and the store
local function adopt_env_into_repo(old, name)
  local b = make_repo(name)
  vim.fn.writefile({ '.env' }, b .. '/.gitignore')
  cd(b)
  restart()
  local _, store = mods()
  local ok, res = adopt_review(old)
  return ok, res, b, store
end

-- Nothing of a review was put in the repo b by a refused adopt
local function assert_nothing_adopted(b)
  assert.length(vim.fn.glob(repo_dir(b) .. '/events/*.jsonl', true, true), 0, 'no segment in the repo')
  assert.length(snapshot_files(repo_dir(b)), 0, 'no snapshot in the repo')
  assert.length(temps_under(repo_dir(b)), 0, 'no staging dir left')
end

storage_test('qfr.lua adopt into a repo refuses a review with a comment on a file git ignores', function()
  local _, old = plain_env_review('ienv')
  local before = review_bytes(old)
  assert.truthy(before['events/000001.jsonl']:find('hunter2', 1, true), 'the review holds the secret')
  local ok, reason, b, store = adopt_env_into_repo(old, 'ienvrepo')
  assert.falsy(ok, 'not adopted')
  assert.equals(reason, 'it has comments on .env: git ignores it, and its snapshot' .. ADOPT_NOTE, 'the reason')
  assert.truthy(vim.deep_equal(review_bytes(old), before), 'the old dir is unchanged')
  assert_nothing_adopted(b)
  assert.length(store.all(), 0, 'nothing loaded')
  assert.equals(read_bytes(b .. '/.gitignore'), '.env\n', 'the repo is as it was')
end)

storage_test('qfr.lua adopt into a repo names the first refused file and counts the others', function()
  local a, old = plain_env_review('imore')
  local _, store = mods()
  vim.fn.writefile({ 'x', 'y' }, a .. '/.secret')
  vim.fn.writefile({ 'x', 'y' }, a .. '/.token')
  assert.truthy(store.add({ filename = a .. '/.secret', lnum = 1, kind = 'note', body = 's' }), 'added')
  assert.truthy(store.add({ filename = a .. '/.token', lnum = 1, kind = 'note', body = 't' }), 'added')
  local b = make_repo('imorerepo')
  vim.fn.writefile({ '.env', '.secret', '.token' }, b .. '/.gitignore')
  cd(b)
  restart()
  local ok, reason = adopt_review(old)
  assert.falsy(ok, 'not adopted')
  assert.equals(reason, 'it has comments on .env: git ignores it, and its snapshot' .. ADOPT_NOTE
    .. ' (and 2 more files)', 'the first in sorted order, then the count')
  assert_nothing_adopted(b)
end)

storage_test('qfr.lua adopt into a repo still refuses a deleted or cleared comment on a file git ignores', function()
  local a, old, store = plain_env_review('idel')
  local id = store.all()[1].id
  assert.equals(store.remove(id), 1, 'the .env comment is deleted')
  for i = 1, 25 do
    local other = a .. '/other' .. i .. '.txt'
    vim.fn.writefile({ 'a', 'b' }, other)
    assert.truthy(store.add({ filename = other, lnum = 1, kind = 'note', body = 'o' .. i }), 'added')
  end
  assert.truthy(store.remove_if(function(c) return c.body:match('^o%d+$') end), 'the others are deleted')
  assert.length(store.all(), 1, 'one live comment left')
  local ok, reason, b = adopt_env_into_repo(old, 'idelrepo')
  assert.falsy(ok, 'a deleted comment refuses')
  assert.truthy(reason:find('it has comments on .env: git ignores it', 1, true), 'naming .env: ' .. tostring(reason))
  assert_nothing_adopted(b)

  local _, old2, store2 = plain_env_review('iclr')
  assert.truthy(store2.clear(), 'cleared')
  ok, reason, b = adopt_env_into_repo(old2, 'iclrrepo')
  assert.falsy(ok, 'a cleared comment refuses')
  assert.truthy(reason:find('it has comments on .env: git ignores it', 1, true), 'naming .env: ' .. tostring(reason))
  assert_nothing_adopted(b)
end)

storage_test('qfr.lua adopt into a repo refuses a comment outside the repo, and when git cannot check', function()
  local a = make_plain('iout')
  local _, outside = make_plain('ielsewhere')
  write_absolute_review(stdpath_dir(a), { { id = 'out', filename = outside, lnum = 1 } })
  local b = make_repo('ioutrepo')
  cd(b)
  restart()
  local ok, reason = adopt_review(stdpath_dir(a))
  assert.falsy(ok, 'not adopted')
  assert.equals(reason, 'it has comments on ' .. outside .. ': it is outside the repo, and its snapshot' .. ADOPT_NOTE,
    'the outside reason')
  assert_nothing_adopted(b)

  local c, _ = make_plain('igit')
  write_absolute_review(stdpath_dir(c), { { id = 'x', filename = 'igit.txt', lnum = 1 } })
  local d = make_repo('igitrepo')
  cd(d)
  restart()
  local original = vim.system
  vim.system = function(cmd, opts)
    if vim.tbl_contains(cmd, 'check-ignore') then
      return { wait = function() return { code = 128, signal = 0, stdout = '', stderr = 'fatal: boom\n' } end }
    end
    return original(cmd, opts)
  end
  local pok, perr = pcall(function()
    ok, reason = adopt_review(stdpath_dir(c))
  end)
  vim.system = original
  if not pok then error(perr, 0) end
  assert.falsy(ok, 'not adopted')
  assert.equals(reason, 'it has comments on igit.txt: git could not check it: fatal: boom', 'git\'s error')
  assert_nothing_adopted(d)
end)

storage_test('qfr.lua adopt into a repo refuses a review with a damaged event', function()
  local log = require('review.log')
  local env = { id = 'env1', filename = '.env', kind = 'note', body = 'secret', lnum = 1, end_lnum = 1, created_at = 1 }
  local function attempt(name, lines)
    local a = make_plain(name)
    local old = stdpath_dir(a)
    vim.fn.mkdir(old .. '/events', 'p')
    vim.fn.writefile(lines, old .. '/events/000001.jsonl', 'b')
    local before = review_bytes(old)
    local b = make_repo(name .. 'repo')
    cd(b)
    restart()
    local ok, reason = adopt_review(old)
    assert.falsy(ok, name .. ': not adopted')
    assert.equals(reason, '000001.jsonl has a damaged event, whose file can\'t be checked', name .. ': the reason')
    assert.truthy(vim.deep_equal(review_bytes(old), before), name .. ': the old dir is unchanged')
    assert_nothing_adopted(b)
  end
  local header = vim.json.encode(log.segment_header(log.new_journal_id(), 1))
  -- A torn add on .env, with a later append glued on its end
  local torn = vim.json.encode(log.event('add', { comment = env })):sub(1, 60)
  local later = vim.json.encode(log.event('add', { comment = vim.tbl_extend('force', env, { id = 'ok1', filename = 'ok.txt' }) }))
  attempt('idmg', { header, torn .. later, '' })
  -- A delete whose add is not in the segment, and that carries no record
  attempt('idmg2', { header, vim.json.encode(log.event('delete', { id = 'env1' })), '' })
end)

-- One-shot whole-review commands run in the review of the file they are
-- invoked from, not the cwd's (see scope.lua)

-- The lines printed while fn runs
local function printing(fn)
  local lines = {}
  local original = _G.print
  _G.print = function(...) table.insert(lines, table.concat(vim.tbl_map(tostring, { ... }), ' ')) end
  local ok, err = pcall(fn)
  _G.print = original
  if not ok then error(err, 0) end
  return lines
end

-- A repo A with a comment on its file and a repo B, the cwd in B, with
-- two comments on its file; returns A, B, their files and buffers (the
-- current one is B's)
local function two_reviews(name)
  local a, file_a = make_repo(name .. 'a')
  local b, file_b = make_repo(name .. 'b')
  cd(b)
  restart()
  local buf_a = open_at_2(file_a)
  qf.add_comment('NOTE', nil, 'in A')
  local buf_b = open_at_2(file_b)
  qf.add_comment('NOTE', nil, 'in B')
  vim.fn.cursor(3, 1)
  qf.add_comment('NOTE', nil, 'second in B')
  return a, b, file_a, file_b, buf_a, buf_b
end

storage_test('history, ID completion and clear from a file of another worktree use its review', function()
  local a, b, file_a, _, buf_a, buf_b = two_reviews('osh')
  local scratch
  local ok, err = pcall(function()
    local id_a = saved(repo_dir(a) .. '/events')[1].id
    local ids_b = vim.tbl_map(function(c) return c.id end, saved(repo_dir(b) .. '/events'))
    assert.length(ids_b, 2, 'B holds its two comments')
    local journal_b = repo_dir(b) .. '/events/000001.jsonl'
    local before_b = read_bytes(journal_b)
    local marks_b = extmarks(buf_b)
    assert.equals(require('review.store').events_dir(), repo_dir(b) .. '/events', 'the cwd is in B')

    vim.api.nvim_set_current_buf(buf_a)
    local rows = qf.history_rows()
    assert.length(rows, 1, 'A\'s history has one event')
    assert.truthy(rows[1].text:find(file_a, 1, true), 'it is the comment on A\'s file')
    assert.truthy(vim.deep_equal(qf.complete_ids(''), { id_a }), 'completion sees only A')
    assert.length(qf.complete_trash_ids(''), 0, 'A\'s trash is empty')

    local lines = printing(function() qf.clear_review({ confirm = false }) end)
    assert.equals(table.concat(lines, '\n'), 'Review cleared', 'cleared')
    assert.length(test_helper.log_ops(repo_dir(a) .. '/events', 'clear'), 1, 'A logged a clear')
    assert.equals(read_bytes(journal_b), before_b, 'B\'s journal is unchanged')
    assert.equals(extmarks(buf_b), marks_b, 'B\'s signs are unchanged')
    assert.equals(#saved(repo_dir(b) .. '/events'), 2, 'B\'s comments are live')
    assert.truthy(vim.deep_equal(qf.complete_trash_ids(''), { id_a }), 'A\'s trash holds its comment')

    -- A buffer with no file belongs to the cwd's review
    scratch = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(scratch)
    local seen = qf.complete_ids('')
    table.sort(ids_b)
    assert.truthy(vim.deep_equal(seen, ids_b), 'completion from an unnamed buffer sees B')
    assert.length(qf.history_rows(), 2, 'history from an unnamed buffer sees B')
    assert.length(qf.complete_trash_ids(''), 0, 'B\'s trash is empty')

    -- Restore from A's file brings A's comment back, not B's
    vim.api.nvim_set_current_buf(buf_a)
    lines = printing(function() qf.restore_comment(id_a) end)
    assert.equals(table.concat(lines, '\n'), 'Restored 1 comment(s)', 'restored in A')
    assert.equals(#saved(repo_dir(a) .. '/events'), 1, 'A\'s comment is live again')
    assert.equals(read_bytes(journal_b), before_b, 'B\'s journal is still unchanged')
  end)
  vim.cmd('only')
  for _, buf in ipairs({ buf_a, buf_b, scratch or -1 }) do pcall(vim.cmd, 'bwipeout! ' .. buf) end
  if not ok then error(err, 0) end
end)

storage_test('summary, load and next-comment from a file of another worktree use its review', function()
  local _, _, file_a, _, buf_a, buf_b = two_reviews('osm')
  local ok, err = pcall(function()
    vim.api.nvim_set_current_buf(buf_a)
    vim.fn.cursor(1, 1)
    local lines = printing(function() qf.summary() end)
    assert.truthy(lines[1]:find('Review: 1 total', 1, true), 'A\'s one comment: ' .. tostring(lines[1]))
    assert.equals(qf.summary_data().total, 1, 'summary_data counts A\'s')
    lines = printing(function() qf.load_review() end)
    assert.equals(lines[1], 'Review loaded: 1 comments', 'A\'s journal replayed')

    qf.jump_comment(1)
    assert.equals(vim.api.nvim_get_current_buf(), buf_a, 'the jump stays in A\'s file')
    assert.equals(vim.fn.line('.'), 2, 'at A\'s comment')
    assert.equals(vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p'), file_a, 'on A\'s file')

    vim.api.nvim_set_current_buf(buf_b)
    lines = printing(function() qf.summary() end)
    assert.truthy(lines[1]:find('Review: 2 total', 1, true), 'B\'s two comments: ' .. tostring(lines[1]))
  end)
  vim.cmd('only')
  for _, buf in ipairs({ buf_a, buf_b }) do pcall(vim.cmd, 'bwipeout! ' .. buf) end
  if not ok then error(err, 0) end
end)

-- Put the test configuration back for the files that run after this one
cd(original_cwd)
vim.env.XDG_DATA_HOME = original_data_home
test_helper.cleanup_test_environment()

return assert
