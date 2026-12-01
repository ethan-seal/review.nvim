-- Tests for the headless entry point (scripts/qfr.lua, cli.lua): each run is
-- a separate `nvim --clean -l` in a temp git repo, with its own
-- XDG_DATA_HOME and no setup(), as the external review tools run it
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning headless CLI tests...')

local script = test_helper.root .. '/scripts/qfr.lua'

-- An empty dir for stdpath('data') of the children
local function fresh_data()
  local dir = vim.fn.tempname() .. '-data'
  vim.fn.mkdir(dir, 'p')
  return dir
end

-- A temp git repo holding `name`.txt with lines 1-5; returns its real path
-- and the file
local function make_repo(name)
  local dir = vim.fn.tempname() .. '-' .. name
  vim.fn.mkdir(dir, 'p')
  -- Hermetic: no global or system git config
  local r = vim.system({ 'git', '-c', 'init.defaultBranch=main', 'init', '-q', dir },
    { text = true, env = { GIT_CONFIG_GLOBAL = '/dev/null', GIT_CONFIG_NOSYSTEM = '1' } }):wait()
  assert.equals(r.code, 0, 'git init ' .. dir)
  local real = vim.uv.fs_realpath(dir)
  local file = real .. '/' .. name .. '.txt'
  vim.fn.writefile({ 'line 1', 'line 2', 'line 3', 'line 4', 'line 5' }, file)
  return real, file
end

-- Run qfr.lua with `args` in `dir`; returns { code, stdout, stderr }
local function qfr(dir, data, ...)
  return vim.system({ vim.v.progpath, '--clean', '-l', script, ... },
    { cwd = dir, env = { XDG_DATA_HOME = data }, text = true }):wait()
end

local function export(dir, data)
  local r = qfr(dir, data, 'export')
  assert.equals(r.code, 0, 'export exits 0: ' .. tostring(r.stderr))
  local ok, list = pcall(vim.json.decode, r.stdout, { luanil = { object = true } })
  assert.truthy(ok, 'export stdout is JSON: ' .. tostring(r.stdout))
  return list, r
end

-- Add a comment in another headless Neovim in `dir` (no setup() either),
-- anchored to its file's lines as the plugin anchors one
local function add(dir, data, item)
  local code = string.format("local store = require('review.store') "
    .. "local item = vim.json.decode(%q) "
    .. "vim.cmd.edit(vim.fn.fnameescape(item.filename)) "
    .. "local ok = store.with_location(function() "
    .. "  local context = require('review.context') "
    .. "  item.anchor = context.anchor(item.lnum, item.end_lnum, (context.snapshot_buffer(0))) "
    .. "  return store.add(item) end) "
    .. "if not ok then vim.cmd('cquit 3') end", vim.json.encode(item))
  local r = vim.system({ vim.v.progpath, '--clean', '--headless', '--cmd', 'set rtp^=' .. test_helper.root,
    '-c', 'lua ' .. code, '-c', 'qall!' }, { cwd = dir, env = { XDG_DATA_HOME = data }, text = true }):wait()
  assert.equals(r.code, 0, 'add exits 0: ' .. tostring(r.stderr))
end

-- Approve comment `id` in another headless Neovim in `dir`, as
-- :ReviewApprove does (qfr.lua has no approve command: approving is the
-- reviewer's)
local function approve(dir, data, id)
  local code = string.format(
    "local store = require('review.store') local res = store.set_approve(%q, true, store.fingerprint(store.get(%q))) "
    .. "if res ~= 'replied' then vim.cmd('cquit 3') end", id, id)
  local r = vim.system({ vim.v.progpath, '--clean', '--headless', '--cmd', 'set rtp^=' .. test_helper.root,
    '-c', 'lua ' .. code, '-c', 'qall!' }, { cwd = dir, env = { XDG_DATA_HOME = data }, text = true }):wait()
  assert.equals(r.code, 0, 'approve exits 0: ' .. tostring(r.stderr))
end

-- The journal of the repo `dir`: in the repo (`data` is not used: the
-- review of a git repo is not under stdpath('data'))
local function events_path(dir, data)
  local _ = data
  return vim.uv.fs_realpath(dir) .. '/.review/events'
end

-- The registry of roots: its file in the data dir `data`, decoded ({} when
-- there is none)
local function roots_file(data)
  local path = data .. '/nvim/review/roots.json'
  if vim.uv.fs_stat(path) == nil then return {} end
  return vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
end

-- The entry of `root` in `list`, or nil
local function entry_of(list, root)
  for _, e in ipairs(list) do
    if e.root == root then return e end
  end
end

assert.run_test('a comment in each of two repos registers both roots in roots.json', function()
  local data = fresh_data()
  local a, afile = make_repo('rootsa')
  local b, bfile = make_repo('rootsb')
  add(a, data, { filename = afile, lnum = 1, end_lnum = 1, kind = 'note', body = 'in a' })
  add(b, data, { filename = bfile, lnum = 1, end_lnum = 1, kind = 'note', body = 'in b' })
  add(a, data, { filename = afile, lnum = 2, end_lnum = 2, kind = 'note', body = 'a again' })
  local list = roots_file(data)
  assert.length(list, 2, 'two entries')
  for _, repo in ipairs({ a, b }) do
    local e = entry_of(list, repo)
    assert.truthy(e, 'an entry for ' .. repo)
    assert.equals(e.dir, repo .. '/.review', 'its in-repo dir')
    assert.truthy(type(e.last_seen) == 'number' and e.last_seen > 1.7e9, 'a Unix time in seconds')
  end
  local text = table.concat(vim.fn.readfile(data .. '/nvim/review/roots.json'), '\n')
  assert.truthy(text:find('^%[{"root":"[^"]*","dir":"[^"]*","last_seen":%d+},{"root":'), 'the file\'s shape: ' .. text)
end)

assert.run_test('a comment in a dir outside git writes no roots.json', function()
  local data = fresh_data()
  local dir = vim.fn.tempname() .. '-plain'
  vim.fn.mkdir(dir, 'p')
  local file = vim.uv.fs_realpath(dir) .. '/plain.txt'
  vim.fn.writefile({ 'line 1', 'line 2' }, file)
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'outside git' })
  assert.equals(vim.uv.fs_stat(data .. '/nvim/review/roots.json'), nil, 'no roots.json')
  assert.equals(#export(dir, data), 1, 'the comment is in the review')
end)

assert.run_test('an unwritable registry warns once per session and the comment is still added', function()
  local data = fresh_data()
  local dir, file = make_repo('rootsro')
  vim.fn.mkdir(data .. '/nvim/review', 'p')
  assert.truthy(vim.uv.fs_chmod(data .. '/nvim/review', 365), 'review/ made read-only') -- 0555
  local code = string.format("local store = require('review.store') "
    .. "vim.cmd.edit(%q) "
    .. "local context = require('review.context') "
    .. "for i = 1, 2 do "
    .. "  local item = { filename = %q, lnum = i, end_lnum = i, kind = 'note', body = 'c' .. i } "
    .. "  item.anchor = context.anchor(i, i, (context.snapshot_buffer(0))) "
    .. "  if not store.add(item) then vim.cmd('cquit 3') end "
    .. "end", file, file)
  local r = vim.system({ vim.v.progpath, '--clean', '--headless', '--cmd', 'set rtp^=' .. test_helper.root,
    '-c', 'lua ' .. code, '-c', 'qall!' }, { cwd = dir, env = { XDG_DATA_HOME = data }, text = true }):wait()
  vim.uv.fs_chmod(data .. '/nvim/review', 493)
  assert.equals(r.code, 0, 'both adds succeed: ' .. tostring(r.stderr))
  assert.equals(#export(dir, data), 2, 'both comments are in the review')
  local _, n = r.stderr:gsub('review: could not record ' .. vim.pesc(dir) .. ' in '
    .. vim.pesc(data .. '/nvim/review/roots.json') .. ': ', '')
  assert.equals(n, 1, 'the warning once: ' .. tostring(r.stderr))
  assert.equals(vim.uv.fs_stat(data .. '/nvim/review/roots.json'), nil, 'no roots.json')
end)

assert.run_test('Neovims adding at the same time all end up in roots.json', function()
  local data = fresh_data()
  local procs, repos = {}, {}
  for i = 1, 4 do
    local dir, file = make_repo('rootsc' .. i)
    table.insert(repos, dir)
    local item = { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'c' }
    local code = string.format("local store = require('review.store') "
      .. "local item = vim.json.decode(%q) "
      .. "vim.cmd.edit(vim.fn.fnameescape(item.filename)) "
      .. "local context = require('review.context') "
      .. "item.anchor = context.anchor(item.lnum, item.end_lnum, (context.snapshot_buffer(0))) "
      .. "if not store.add(item) then vim.cmd('cquit 3') end", vim.json.encode(item))
    table.insert(procs, vim.system({ vim.v.progpath, '--clean', '--headless', '--cmd',
        'set rtp^=' .. test_helper.root, '-c', 'lua ' .. code, '-c', 'qall!' },
      { cwd = dir, env = { XDG_DATA_HOME = data }, text = true }))
  end
  for _, p in ipairs(procs) do
    local r = p:wait()
    assert.equals(r.code, 0, 'add exits 0: ' .. tostring(r.stderr))
  end
  local list = roots_file(data)
  assert.length(list, 4, 'four entries')
  for _, repo in ipairs(repos) do
    assert.truthy(entry_of(list, repo), 'an entry for ' .. repo)
  end
end)

assert.run_test('export of an empty project prints []', function()
  local dir = make_repo('empty')
  local r = qfr(dir, fresh_data(), 'export')
  assert.equals(r.code, 0, 'exit 0')
  assert.equals(r.stdout, '[]\n', 'an empty array')
end)

assert.run_test('export prints every comment with its fields', function()
  local dir, file = make_repo('fields')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 2, end_lnum = 4, kind = 'issue', body = 'range one' })
  add(dir, data, { filename = file, lnum = 5, end_lnum = 5, kind = 'note', body = 'multi\nline' })
  local list, run = export(dir, data)
  assert.length(list, 2, 'two comments')
  local a, b = list[1], list[2]
  local _, empty_replies = run.stdout:gsub('"replies":%[%]', '')
  assert.equals(empty_replies, 2, 'no turns: "replies":[] for each comment: ' .. run.stdout)
  assert.equals(a.approved, false, 'not approved')
  assert.equals(b.approved, false, 'not approved')
  assert.truthy(type(a.id) == 'string' and a.id ~= '', 'id exported')
  assert.equals(a.filename, file, 'absolute filename')
  assert.equals(a.kind, 'issue', 'kind')
  assert.equals(a.body, 'range one', 'body')
  assert.equals(a.lnum, 2, 'lnum')
  assert.equals(a.end_lnum, 4, 'end_lnum')
  assert.equals(a.response, nil, 'no response yet')
  assert.equals(b.body, 'multi\nline', 'multi-line body')
  assert.equals(b.lnum, 5, 'second lnum')
end)

assert.run_test('export lists comments with no file or line after the placed ones, with null fields', function()
  local dir, file = make_repo('unplaced')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'placed' })
  local segment = test_helper.segments_of(events_path(dir, data))[1].path
  local fh = io.open(segment, 'ab')
  assert.truthy(fh, 'journal segment opened')
  ---@cast fh file*
  fh:write(test_helper.add_line({ id = '00000000000000d1', kind = 'issue', body = 'no file', lnum = 3 }, 1), '\n')
  fh:write(test_helper.add_line({ id = '00000000000000d2', filename = file, kind = 'praise', body = 'no line' }, 2), '\n')
  fh:write(test_helper.add_line({ id = '00000000000000d3' }, 3), '\n')
  fh:close()
  local r = qfr(dir, data, 'export')
  assert.equals(r.code, 0, 'export exits 0: ' .. tostring(r.stderr))
  local list = vim.json.decode(r.stdout)
  assert.length(list, 4, 'all four comments: ' .. r.stdout)
  assert.equals(list[1].body, 'placed', 'the placed one first')
  assert.equals(list[1].lnum, 1, 'it keeps its line')
  local no_file = list[2]
  assert.equals(no_file.body, 'no file', 'then the unplaced ones, in journal order')
  assert.equals(no_file.kind, 'issue', 'kind')
  assert.equals(no_file.filename, vim.NIL, 'filename null')
  assert.equals(no_file.lnum, vim.NIL, 'lnum null')
  assert.equals(no_file.end_lnum, vim.NIL, 'end_lnum null')
  assert.truthy(r.stdout:find('"filename":null', 1, true), 'filename is a key, null')
  assert.equals(list[3].filename, file, 'a comment with a file and no line keeps its filename')
  assert.equals(list[3].lnum, vim.NIL, 'its lnum is null')
  assert.equals(list[4].kind, 'note', 'no kind: note')
  assert.equals(list[4].body, '', 'no body: empty')
  local approved = qfr(dir, data, 'approved')
  assert.equals(approved.stdout, '[]\n', 'none approved')
end)

-- The agent reply turns of comment `id` in the journal of `dir`, as the
-- reply events logged for it, in order
local function agent_turns(dir, data, id)
  return vim.tbl_filter(function(ev)
    return ev.id == id and ev.author == 'agent' and ev.kind == 'reply'
  end, test_helper.log_ops(events_path(dir, data), 'reply'))
end

assert.run_test('respond adds an agent turn each time; export shows the newest', function()
  local dir, file = make_repo('respond')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 3, end_lnum = 3, kind = 'issue', body = 'fix me' })
  local id = export(dir, data)[1].id
  local r = qfr(dir, data, 'respond', id, 'Will fix: it\'s "quoted"')
  assert.equals(r.code, 0, 'respond exits 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'respond prints nothing')
  assert.equals(export(dir, data)[1].response, 'Will fix: it\'s "quoted"', 'response exported')

  r = qfr(dir, data, 'respond', id, 'Fixed')
  assert.equals(r.code, 0, 'a second respond exits 0: ' .. tostring(r.stderr))
  local turns = agent_turns(dir, data, id)
  assert.length(turns, 2, 'the record has two agent turns')
  assert.equals(turns[1].text, 'Will fix: it\'s "quoted"', 'the first is kept')
  assert.equals(turns[2].text, 'Fixed', 'then the second')
  assert.equals(export(dir, data)[1].response, 'Fixed', 'export shows the second text')

  local c = export(dir, data)[1]
  assert.length(c.replies, 2, 'two replies exported')
  assert.equals(c.approved, false, 'not approved yet')
  approve(dir, data, id)
  c = export(dir, data)[1]
  assert.length(c.replies, 3, 'two agent turns and an approve')
  local shown = vim.tbl_map(function(t) return t.author .. ' ' .. t.kind .. ' ' .. tostring(t.text) end, c.replies)
  assert.equals(table.concat(shown, '|'), 'agent reply Will fix: it\'s "quoted"|agent reply Fixed|user approve nil',
    'replies in turn order')
  for i, t in ipairs(c.replies) do
    assert.equals(type(t.ts), 'number', 'reply ' .. i .. ' has its ts')
    assert.equals(t.eid, nil, 'reply ' .. i .. ' has no eid')
  end
  assert.equals(c.approved, true, 'approved')
  assert.equals(c.response, 'Fixed', 'response is still the second text')

  r = qfr(dir, data, 'respond', id, 'Fixed')
  assert.equals(r.code, 0, 'the same text again exits 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'and prints nothing')
  assert.length(agent_turns(dir, data, id), 3, 'and adds a third turn')
  assert.equals(export(dir, data)[1].response, 'Fixed', 'export still shows it')
  assert.equals(export(dir, data)[1].approved, false, 'a new answer ends the approval')
  assert.length(test_helper.log_ops(events_path(dir, data), 'reply'), 4, 'four reply events in all')
  assert.length(test_helper.log_ops(events_path(dir, data), 'update'), 0, 'no update logged')
end)

assert.run_test('approved prints only the approved comments', function()
  local dir, file = make_repo('approved')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 2, end_lnum = 2, kind = 'issue', body = 'fix me' })
  add(dir, data, { filename = file, lnum = 4, end_lnum = 4, kind = 'note', body = 'not this one' })
  local list = export(dir, data)
  local id = list[1].id

  local r = qfr(dir, data, 'approved')
  assert.equals(r.code, 0, 'approved exits 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '[]\n', 'nothing approved yet: an empty array')

  assert.equals(qfr(dir, data, 'respond', id, 'Will rename it').code, 0, 'respond')
  assert.equals(qfr(dir, data, 'respond', list[2].id, 'Noted').code, 0, 'respond to the other')
  assert.equals(qfr(dir, data, 'approved').stdout, '[]\n', 'answered is not approved')

  approve(dir, data, id)
  r = qfr(dir, data, 'approved')
  assert.equals(r.code, 0, 'approved exits 0: ' .. tostring(r.stderr))
  local ok, got = pcall(vim.json.decode, r.stdout, { luanil = { object = true } })
  assert.truthy(ok, 'approved stdout is JSON alone: ' .. tostring(r.stdout))
  assert.length(got, 1, 'that comment alone')
  assert.equals(got[1].id, id, 'the approved comment')
  assert.equals(got[1].approved, true, 'marked approved')
  assert.equals(got[1].response, 'Will rename it', 'with the fields export prints')
  assert.length(got[1].replies, 2, 'and its replies')
  assert.length(export(dir, data), 2, 'export still prints both')

  assert.equals(qfr(dir, data, 'respond', id, 'Done: renamed it').code, 0, 'respond again')
  r = qfr(dir, data, 'approved')
  assert.equals(r.code, 0, 'approved exits 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '[]\n', 'a new answer ends the approval')
end)

assert.run_test('respond to an unknown id fails on stderr', function()
  local dir, file = make_repo('missing')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'x' })
  local r = qfr(dir, data, 'respond', 'ffffffffffffffff', 'text')
  assert.equals(r.code, 1, 'exit 1')
  assert.equals(r.stdout, '', 'nothing on stdout')
  assert.truthy(r.stderr:find('ffffffffffffffff', 1, true), 'stderr names the id')
  assert.length(test_helper.log_ops(events_path(dir, data), 'reply'), 0, 'no reply logged')
end)

assert.run_test('clear empties the review with one clear event', function()
  local dir, file = make_repo('clear')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'a' })
  add(dir, data, { filename = file, lnum = 2, end_lnum = 2, kind = 'note', body = 'b' })
  local r = qfr(dir, data, 'clear')
  assert.equals(r.code, 0, 'clear exits 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'clear prints nothing')
  assert.length(export(dir, data), 0, 'review empty')
  assert.length(test_helper.log_ops(events_path(dir, data), 'clear'), 1, 'one clear logged')
  assert.equals(qfr(dir, data, 'clear').code, 0, 'clearing an empty review exits 0')
  assert.length(test_helper.log_ops(events_path(dir, data), 'clear'), 1, 'nothing more logged')
end)

-- Run `code` in a headless Neovim in `dir` (no setup()); returns its result
local function headless(dir, data, code)
  return vim.system({ vim.v.progpath, '--clean', '--headless', '--cmd', 'set rtp^=' .. test_helper.root,
    '-c', 'lua ' .. code, '-c', 'qall!' }, { cwd = dir, env = { XDG_DATA_HOME = data }, text = true }):wait()
end

-- A repo with three comments; returns dir, data and their ids in order
local function three(name)
  local dir, file = make_repo(name)
  local data = fresh_data()
  for i = 1, 3 do
    add(dir, data, { filename = file, lnum = i, end_lnum = i, kind = 'note', body = 'c' .. i })
  end
  local ids = {}
  for _, c in ipairs(export(dir, data)) do table.insert(ids, c.id) end
  assert.length(ids, 3, 'three comments')
  return dir, data, ids
end

assert.run_test('clear <id>... removes only those comments, in one clear event', function()
  local dir, data, ids = three('clear-ids')
  local r = qfr(dir, data, 'clear', ids[1], ids[2])
  assert.equals(r.code, 0, 'exit 0: ' .. tostring(r.stderr))
  local cleared = test_helper.log_ops(events_path(dir, data), 'clear')
  assert.length(cleared, 1, 'one clear logged')
  local logged = {}
  for _, c in ipairs(cleared[1].comments) do table.insert(logged, c.id) end
  table.sort(logged)
  local want = { ids[1], ids[2] }
  table.sort(want)
  assert.equals(table.concat(logged, ' '), table.concat(want, ' '), 'the clear lists the two ids')
  local left = export(dir, data)
  assert.length(left, 1, 'one comment left')
  assert.equals(left[1].id, ids[3], 'the third is left')
  -- :ReviewRestore with no id restores the last removal: both
  local out = vim.fn.tempname()
  local lr = headless(dir, data, string.format("vim.fn.writefile({ table.concat("
    .. "require('review.store').last_removal().ids, ' ') }, %q)", out))
  assert.equals(lr.code, 0, 'last_removal exits 0: ' .. tostring(lr.stderr))
  local got = vim.split(vim.fn.readfile(out)[1] or '', ' ')
  table.sort(got)
  assert.equals(table.concat(got, ' '), table.concat(want, ' '), 'last_removal names both')
end)

assert.run_test('clear <id>... with an unknown or trashed id clears nothing', function()
  local dir, data, ids = three('clear-bad')
  local rm = headless(dir, data, string.format(
    "if not require('review.store').remove(%q) then vim.cmd('cquit 3') end", ids[2]))
  assert.equals(rm.code, 0, 'remove exits 0: ' .. tostring(rm.stderr))
  local unknown = 'ffffffffffffffff'
  local r = qfr(dir, data, 'clear', ids[1], unknown, ids[2])
  assert.equals(r.code, 1, 'exit 1')
  assert.length(test_helper.log_ops(events_path(dir, data), 'clear'), 0, 'no clear logged')
  local live = {}
  for _, c in ipairs(export(dir, data)) do live[c.id] = true end
  assert.truthy(live[ids[1]], 'the live one is still there')
  local lines = vim.split(vim.trim(r.stderr), '\n')
  assert.length(lines, 1, 'one line on stderr: ' .. r.stderr)
  assert.equals(lines[1], 'review: not clearing: no live comment with id ' .. unknown .. ', ' .. ids[2],
    'stderr names the other two')

  local r2 = qfr(dir, data, 'clear', unknown, 'eeeeeeeeeeeeeeee')
  assert.equals(r2.code, 1, 'only unknown ids: exit 1')
  assert.length(test_helper.log_ops(events_path(dir, data), 'clear'), 0, 'still no clear logged')
end)

assert.run_test('export of a review that cannot be read fails with nothing on stdout', function()
  local dir = make_repo('unreadable')
  local data = fresh_data()
  local events = events_path(dir, data)
  vim.fn.mkdir(events, 'p')
  vim.fn.writefile({ '{"op":"add","not":"a header"}' }, events .. '/000001.jsonl')
  local r = qfr(dir, data, 'export')
  assert.equals(r.code, 1, 'exit 1: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'nothing on stdout')
  assert.truthy(r.stderr:find('could not read the review', 1, true), 'error on stderr: ' .. tostring(r.stderr))
end)

assert.run_test('export gives the line a comment moved to after an edit on disk', function()
  local dir, file = make_repo('moved')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 3, end_lnum = 4, kind = 'issue', body = 'tracked' })
  local lines = vim.fn.readfile(file)
  table.insert(lines, 1, 'new first line')
  table.insert(lines, 1, 'another')
  vim.fn.writefile(lines, file)
  local c = export(dir, data)[1]
  assert.equals(c.lnum, 5, 'lnum relocated')
  assert.equals(c.end_lnum, 6, 'end_lnum relocated')
end)

assert.run_test('each project sees its own review', function()
  local a, fa = make_repo('proja')
  local b = make_repo('projb')
  local data = fresh_data()
  add(a, data, { filename = fa, lnum = 1, end_lnum = 1, kind = 'note', body = 'in a' })
  assert.length(export(a, data), 1, 'a has its comment')
  assert.length(export(b, data), 0, 'b has none')
  assert.equals(qfr(b, data, 'clear').code, 0, 'clear in b')
  assert.length(export(a, data), 1, 'a untouched by clear in b')
end)

assert.run_test('in a git repo the review is <repo>/.review/events, which export reads', function()
  local dir, file = make_repo('inrepo')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'in the repo' })
  assert.length(test_helper.log_ops(events_path(dir, data), 'add'), 1, 'the add is in the repo')
  -- Only the registry of roots (roots.json and its locks) is there
  local stored = vim.fn.glob(data .. '/nvim/review/' .. vim.fn.fnamemodify(dir, ':t') .. '-*', true, true)
  assert.length(stored, 0, 'no project dir under stdpath(data)')
  local list = export(dir, data)
  assert.length(list, 1, 'export reads it')
  assert.equals(list[1].body, 'in the repo', 'the comment')
end)

-- Commit everything in `dir` with message `msg`, with no user or system git
-- config; returns the commit's sha
local function commit(dir, msg)
  local env = { GIT_CONFIG_GLOBAL = '/dev/null', GIT_CONFIG_NOSYSTEM = '1' }
  local git = { 'git', '-c', 'user.name=Test', '-c', 'user.email=test@example.com', '-C', dir }
  local r = vim.system(vim.list_extend(vim.deepcopy(git), { 'add', '-A' }), { text = true, env = env }):wait()
  assert.equals(r.code, 0, 'git add: ' .. tostring(r.stderr))
  r = vim.system(vim.list_extend(vim.deepcopy(git), { 'commit', '-q', '-m', msg }), { text = true, env = env }):wait()
  assert.equals(r.code, 0, 'git commit: ' .. tostring(r.stderr))
  r = vim.system(vim.list_extend(vim.deepcopy(git), { 'rev-parse', 'HEAD' }), { text = true, env = env }):wait()
  return vim.trim(r.stdout)
end

assert.run_test('fixes prints the commits whose trailers name the comment', function()
  local dir, file = make_repo('fixes')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 2, end_lnum = 2, kind = 'issue', body = 'fix me' })
  local id = export(dir, data)[1].id
  vim.fn.writefile({ 'line 1', 'fixed', 'line 3', 'line 4', 'line 5' }, file)
  local sha = commit(dir, 'Fix line two\n\nReview-Comment: ' .. id)
  local r = qfr(dir, data, 'fixes', id)
  assert.equals(r.code, 0, 'fixes exits 0: ' .. tostring(r.stderr))
  local ok, list = pcall(vim.json.decode, r.stdout)
  assert.truthy(ok, 'fixes stdout is JSON alone: ' .. tostring(r.stdout))
  assert.length(list, 1, 'one fix commit')
  assert.equals(list[1].sha, sha, 'its sha')
  assert.equals(list[1].subject, 'Fix line two', 'its subject')
  assert.equals(vim.inspect(list[1].ids), vim.inspect({ id }), 'its ids')
end)

assert.run_test('fixes of a comment no commit names prints []', function()
  local dir, file = make_repo('nofix')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'x' })
  commit(dir, 'Unrelated')
  local r = qfr(dir, data, 'fixes', export(dir, data)[1].id)
  assert.equals(r.code, 0, 'fixes exits 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '[]\n', 'an empty array')
end)

assert.run_test('fixes of an unknown id fails on stderr', function()
  local dir, file = make_repo('fixesmissing')
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'x' })
  local r = qfr(dir, data, 'fixes', 'ffffffffffffffff')
  assert.equals(r.code, 1, 'exit 1')
  assert.equals(r.stdout, '', 'nothing on stdout')
  assert.truthy(r.stderr:find('review: no comment with id ffffffffffffffff', 1, true),
    'stderr names the id: ' .. tostring(r.stderr))
end)

assert.run_test('fixes outside a git repo fails on stderr', function()
  -- tempname() is outside any repo, so the review's root is the dir itself
  -- and git log fails there
  local dir = vim.fn.tempname() .. '-nogit'
  vim.fn.mkdir(dir, 'p')
  dir = vim.uv.fs_realpath(dir)
  local file = dir .. '/nogit.txt'
  vim.fn.writefile({ 'line 1', 'line 2' }, file)
  local data = fresh_data()
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'x' })
  local r = qfr(dir, data, 'fixes', export(dir, data)[1].id)
  assert.equals(r.code, 1, 'exit 1: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'nothing on stdout')
  assert.truthy(r.stderr:find('review: could not look up fixes: git log failed', 1, true),
    'the lookup error on stderr: ' .. tostring(r.stderr))
end)

-- A dir outside any repo holding `name`.txt with a comment, its review in
-- stdpath('data') of `data`; returns its real path and that review's dir
-- (location.stdpath_dir)
local function make_plain_review(name, data)
  local dir = vim.fn.tempname() .. '-' .. name
  vim.fn.mkdir(dir, 'p')
  dir = vim.uv.fs_realpath(dir)
  local file = dir .. '/' .. name .. '.txt'
  vim.fn.writefile({ 'line 1', 'line 2', 'line 3' }, file)
  add(dir, data, { filename = file, lnum = 2, end_lnum = 2, kind = 'issue', body = 'from ' .. name })
  local review = data .. '/nvim/review/' .. vim.fn.fnamemodify(dir, ':t') .. '-' .. vim.fn.sha256(dir):sub(1, 12)
  assert.truthy(vim.fn.isdirectory(review .. '/events') == 1, 'the review is in ' .. review)
  return dir, review
end

-- Every file under `dir`, as { [relative path] = bytes }
local function tree(dir)
  local out = {}
  for name, kind in vim.fs.dir(dir, { depth = math.huge }) do
    if kind == 'file' then
      local f = io.open(dir .. '/' .. name, 'rb')
      assert.truthy(f, 'read ' .. name)
      out[name] = f:read('*a')
      f:close()
    end
  end
  return out
end

assert.run_test('adopt copies a moved project\'s review into it', function()
  local data = fresh_data()
  local dir, old = make_plain_review('adoptmu', data)
  local moved = dir .. '-moved'
  assert.truthy(vim.uv.fs_rename(dir, moved), 'project moved')
  assert.length(export(moved, data), 0, 'the moved project has no review')
  local r = qfr(moved, data, 'adopt', old)
  assert.equals(r.code, 0, 'exit 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'nothing on stdout')
  assert.truthy(r.stderr:find('Adopted the review in ' .. old .. ': 1 comments (', 1, true),
    'the report on stderr: ' .. tostring(r.stderr))
  local list = export(moved, data)
  assert.length(list, 1, 'the comment is adopted')
  assert.equals(list[1].body, 'from adoptmu', 'the old dir\'s comment')
  assert.equals(list[1].filename, moved .. '/adoptmu.txt', 'at the file in its new place')
  assert.equals(list[1].lnum, 2, 'at the same line')
end)

assert.run_test('adopt refuses a project that already has a review; both dirs unchanged', function()
  local data = fresh_data()
  local _, old = make_plain_review('adoptxi', data)
  local dir, file = make_repo('adoptnu')
  add(dir, data, { filename = file, lnum = 1, end_lnum = 1, kind = 'note', body = 'its own' })
  local cur = dir .. '/.review'
  local old_before, cur_before = tree(old), tree(cur)
  local r = qfr(dir, data, 'adopt', old)
  assert.equals(r.code, 1, 'exit 1: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '', 'nothing on stdout')
  assert.truthy(r.stderr:find('Not adopting ' .. old .. ': the current project already has a review', 1, true),
    'the refusal on stderr: ' .. tostring(r.stderr))
  assert.truthy(vim.deep_equal(tree(old), old_before), 'the old dir is unchanged')
  assert.truthy(vim.deep_equal(tree(cur), cur_before), 'the current dir is unchanged')
end)

assert.run_test('roots prints both registered roots sorted, nothing else on stdout', function()
  local data = fresh_data()
  local dir = make_repo('rootsp')
  local r = qfr(dir, data, 'roots')
  assert.equals(r.code, 0, 'exit 0: ' .. tostring(r.stderr))
  assert.equals(r.stdout, '[]\n', 'no roots.json: an empty array')
  local a, afile = make_repo('rootsq')
  local b, bfile = make_repo('rootsr')
  add(b, data, { filename = bfile, lnum = 1, end_lnum = 1, kind = 'note', body = 'in b' })
  add(a, data, { filename = afile, lnum = 1, end_lnum = 1, kind = 'note', body = 'in a' })
  r = qfr(dir, data, 'roots')
  assert.equals(r.code, 0, 'exit 0: ' .. tostring(r.stderr))
  assert.equals(r.stderr, '', 'nothing on stderr')
  local list = vim.json.decode(r.stdout)
  assert.length(list, 2, 'both entries: ' .. r.stdout)
  local want = { a, b }
  table.sort(want)
  assert.equals(list[1].root, want[1], 'sorted by root')
  assert.equals(list[2].root, want[2], 'sorted by root')
  for _, e in ipairs(list) do
    assert.equals(e.dir, e.root .. '/.review', 'its dir')
    assert.truthy(type(e.last_seen) == 'number', 'a last_seen')
  end
  assert.equals(vim.trim(r.stdout):find('\n'), nil, 'one line')
end)

assert.run_test('roots leaves out a deleted review and leaves roots.json unchanged', function()
  local data = fresh_data()
  local a, afile = make_repo('rootsd')
  local b, bfile = make_repo('rootse')
  add(a, data, { filename = afile, lnum = 1, end_lnum = 1, kind = 'note', body = 'in a' })
  add(b, data, { filename = bfile, lnum = 1, end_lnum = 1, kind = 'note', body = 'in b' })
  local path = data .. '/nvim/review/roots.json'
  local before = table.concat(vim.fn.readfile(path), '\n')
  vim.fn.delete(a .. '/.review', 'rf')
  local r = qfr(b, data, 'roots')
  assert.equals(r.code, 0, 'exit 0: ' .. tostring(r.stderr))
  local list = vim.json.decode(r.stdout)
  assert.length(list, 1, 'one entry: ' .. r.stdout)
  assert.equals(list[1].root, b, 'the one whose review is left')
  assert.equals(table.concat(vim.fn.readfile(path), '\n'), before, 'roots.json unchanged')
end)

assert.run_test('usage errors exit 2 with usage on stderr', function()
  local dir = make_repo('usage')
  local data = fresh_data()
  for _, args in ipairs({ {}, { 'bogus' }, { 'respond' }, { 'respond', 'id' }, { 'export', 'extra' },
    { 'approved', 'extra' }, { 'fixes' }, { 'fixes', '' }, { 'fixes', 'a', 'b' },
    { 'adopt' }, { 'adopt', '' }, { 'adopt', 'a', 'b' }, { 'roots', 'extra' } }) do
    local r = qfr(dir, data, unpack(args))
    local label = table.concat(args, ' ')
    assert.equals(r.code, 2, 'exit 2 for "' .. label .. '"')
    assert.equals(r.stdout, '', 'nothing on stdout for "' .. label .. '"')
    assert.truthy(r.stderr:find('usage', 1, true), 'usage on stderr for "' .. label .. '"')
  end
end)

return assert
