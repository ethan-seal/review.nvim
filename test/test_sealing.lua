-- Tests for the v3 journal's segments (docs/journal.md): sealing a full
-- segment, loading, history across segments, snapshot GC over segments,
-- and the checkpoint files an older version left behind
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning journal segment tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file([[
line 1
line 2
line 3
line 4
line 5
]])
local abs = vim.fn.fnamemodify(test_file, ':p')
local storage_file = test_helper.storage_file
local events = test_helper.events_path()
local checkpoints = test_helper.checkpoints_path()
local uv = vim.uv or vim.loop

-- Simulate quitting and reopening Neovim with these options
local function restart(opts)
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  qf = require('quickfix-review')
  opts = opts or {}
  if opts.storage_dir == nil then opts.storage_file = opts.storage_file or storage_file end
  qf.setup(opts)
  return qf, require('quickfix-review.store')
end

local function reset(opts)
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  qf, _ = restart(opts)
  qf.clear_review()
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
    if tostring(c.msg):find(text, 1, true) then table.insert(found, c) end
  end
  return found
end

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local data = fh:read('*a')
  fh:close()
  return data
end

local function ids_of(list)
  local out = {}
  for i, c in ipairs(list) do out[i] = c.id end
  return table.concat(out, ',')
end

local function add_at(lnum, kind)
  vim.fn.cursor(lnum, 1)
  qf.add_comment(kind or 'NOTE')
end

local function segs() return test_helper.segments_of(test_helper.events_path()) end

local function inodes()
  local out = {}
  for _, s in ipairs(segs()) do out[s.n] = uv.fs_stat(s.path).ino end
  return out
end

assert.run_test('defaults: 4 MiB segments; nothing seals below', function()
  local config = require('quickfix-review.config')
  assert.equals(config.defaults.segment_max_bytes, 4 * 1024 * 1024, 'segment_max_bytes')
  reset()
  for l = 1, 3 do add_at(l) end
  assert.length(segs(), 1, 'one segment')
  assert.equals(test_helper.log_records(test_helper.events_path())[1].op, 'header', 'it starts with its header')
end)

assert.run_test('log_max_bytes is an alias of segment_max_bytes; log_retention_days is ignored, each noted once', function()
  local calls = capture_notify(function()
    restart({ log_max_bytes = 1234, log_retention_days = 3 })
  end)
  local config = require('quickfix-review.config')
  assert.equals(config.options.segment_max_bytes, 1234, 'the alias applies')
  assert.length(mentioning(calls, 'log_max_bytes is deprecated'), 1, 'a deprecation note')
  assert.length(mentioning(calls, 'log_retention_days is ignored'), 1, 'retention is ignored')
  calls = capture_notify(function()
    restart({ segment_max_bytes = -1 })
  end)
  config = require('quickfix-review.config')
  assert.length(calls, 1, 'one warning: ' .. vim.inspect(calls))
  assert.equals(config.options.segment_max_bytes, config.defaults.segment_max_bytes, 'bad size: default')
  restart({})
end)

assert.run_test('sealing: N+1 holds only its header', function()
  reset()
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added')
  local before = inodes()
  local seg1 = read_bytes(test_helper.segment_path(1))
  local ids = ids_of(store.all())

  local store2
  qf, store2 = restart({ segment_max_bytes = 1 })
  assert.truthy(store2.add({ filename = abs, lnum = 2, kind = 'note', body = 'two' }), 'added, sealing')
  local after = segs()
  assert.length(after, 2, 'a second segment')
  assert.equals(uv.fs_stat(test_helper.segment_path(1)).ino, before[1], 'segment 1 keeps its inode')
  local s1 = read_bytes(test_helper.segment_path(1))
  assert.equals(s1:sub(1, #seg1), seg1, 'segment 1 only grew')
  local s2 = read_bytes(test_helper.segment_path(2))
  local lines = vim.split(s2, '\n', { plain = true, trimempty = true })
  assert.length(lines, 1, 'segment 2 holds only its header')
  local h2 = vim.json.decode(lines[1])
  local h1 = vim.json.decode(vim.split(s1, '\n', { plain = true })[1])
  assert.equals(h2.op, 'header', 'a header')
  assert.equals(h2.journal_id, h1.journal_id, 'of the same journal')
  assert.equals(h2.seg, 2, 'numbered')

  -- The next change lands in segment 2 (and seals it)
  assert.truthy(store2.add({ filename = abs, lnum = 3, kind = 'note', body = 'three' }), 'added')
  assert.equals(uv.fs_stat(test_helper.segment_path(1)).ino, before[1], 'segment 1 still the same file')
  assert.equals(read_bytes(test_helper.segment_path(1)), s1, 'and no longer written')
  assert.length(test_helper.log_ops(test_helper.segment_path(2), 'add'), 1, 'the add went to segment 2')
  local _, store3 = restart({})
  assert.equals(ids_of(store3.all()), ids_of(store2.all()), 'the same after a restart')
  assert.truthy(ids_of(store3.all()):find(ids, 1, true) == 1, 'the first comment first')
  assert.length(test_helper.saved(), 3, 'three comments replayed from the segments')
end)

assert.run_test('history reads back across segments', function()
  reset()
  local store
  qf, store = restart({ segment_max_bytes = 1 })
  add_at(1)
  local id = store.all()[1].id
  assert.equals(store.edit(id, 'edited'), 'edited', 'edited')
  add_at(2)
  assert.truthy(#segs() >= 3, 'several segments')
  local rows = qf.history_rows(id)
  local ops = {}
  for i, r in ipairs(rows) do ops[i] = r.op end
  assert.equals(table.concat(ops, ','), 'add,update', 'the comment\'s events, from both segments')
  assert.length(qf.history_rows(), 3, 'every event')
end)

-- Each writer's add bodies: "<who> <i> " then 100 letters drawn from the
-- seed, so every run still fills segments of 3000 bytes
local function writer_bodies(seed, who)
  local rng = dofile(test_helper.root .. '/test/gen_journal.lua').rng(seed * 2 + (who == 'one' and 0 or 1))
  local out = {}
  for i = 1, 50 do
    local letters = {}
    for k = 1, 100 do letters[k] = string.char(rng:int(97, 122)) end
    out[i] = who .. ' ' .. i .. ' ' .. table.concat(letters)
  end
  return out
end

assert.run_test('two Neovims appending while sealing lose and duplicate nothing', function()
  local seed = tonumber(vim.env.QFR_SEED) or os.time()
  local file = vim.fn.tempname() .. '-sealing.json'
  local script = vim.fn.tempname() .. '-writer.lua'
  vim.fn.writefile({
    'local who, bodies = ...',
    string.format('require("quickfix-review").setup({ storage_file = %q, segment_max_bytes = 3000 })', file),
    'local store = require("quickfix-review.store")',
    'for _, body in ipairs(bodies) do',
    string.format('  if store.add({ filename = %q, lnum = 1, kind = "note", body = body }) then', abs),
    '    io.stdout:write(body .. "\\n")',
    '  end',
    'end',
  }, script)
  local function writer(who)
    local list = {}
    for i, b in ipairs(writer_bodies(seed, who)) do list[i] = string.format('%q', b) end
    return vim.system({
      vim.v.progpath, '--headless', '--clean',
      '--cmd', 'set rtp^=' .. test_helper.root,
      '-c', string.format('lua assert(loadfile(%q))(%q, { %s })', script, who, table.concat(list, ', ')),
      '-c', 'qall!',
    })
  end
  local one, two = writer('one'), writer('two')
  local r1, r2 = one:wait(60000), two:wait(60000)
  local ok, err = pcall(function()
    assert.equals(r1.code, 0, 'writer one exits cleanly: ' .. tostring(r1.stderr))
    assert.equals(r2.code, 0, 'writer two exits cleanly: ' .. tostring(r2.stderr))
    -- The bodies of the adds that succeeded, as each writer printed them
    local printed, wanted = { one = 0, two = 0 }, {}
    for _, out in ipairs({ r1.stdout, r2.stdout }) do
      for body in out:gmatch('(%a+ %d+ %a+)\n') do
        printed[body:match('^(%a+) ')] = printed[body:match('^(%a+) ')] + 1
        wanted[body] = (wanted[body] or 0) + 1
      end
    end
    assert.truthy(printed.one > 0 and printed.two > 0, 'both writers added: ' .. vim.inspect(printed))
    local list = test_helper.segments_of(test_helper.events_path(file))
    assert.truthy(#list >= 3, 'sealed several times: ' .. #list)
    local eids, adds, journal_id = {}, { one = 0, two = 0 }, nil
    for i, s in ipairs(list) do
      assert.equals(s.n, i, 'no gap')
      local records = test_helper.log_records(s.path)
      assert.equals(records[1].op, 'header', s.path .. ' starts with a header')
      journal_id = journal_id or records[1].journal_id
      assert.equals(records[1].journal_id, journal_id, 'one journal')
      for j = 2, #records do
        local ev = records[j]
        assert.equals(ev.op, 'add', 'an add')
        assert.falsy(eids[ev.eid], 'eid ' .. tostring(ev.eid) .. ' logged once')
        eids[ev.eid] = true
        adds[ev.comment.body:match('^(%a+) ')] = adds[ev.comment.body:match('^(%a+) ')] + 1
      end
    end
    assert.equals(adds.one, printed.one, 'every successful add of writer one, once')
    assert.equals(adds.two, printed.two, 'every successful add of writer two, once')
    assert.length(test_helper.saved(test_helper.events_path(file)), printed.one + printed.two, 'every add live')
    assert.falsy(require('quickfix-review.store.lock').held(test_helper.flock_path(file)), 'no lock left behind')
    -- What a fresh sync on that file lists: each printed add, once
    local _, store = restart({ storage_file = file })
    local got = {}
    for _, c in ipairs(store.all()) do got[c.body] = (got[c.body] or 0) + 1 end
    assert.equals(vim.inspect(got), vim.inspect(wanted), 'a fresh sync lists each successful add once')
  end)
  restart({})
  test_helper.remove_storage(file)
  os.remove(script)
  if not ok then
    error(string.format('failed on seed %d (QFR_SEED=%d replays it): %s', seed, seed, tostring(err)), 0)
  end
end)

-- The comments shown after a restart, which replays every event
local function full_replay()
  local store
  qf, store = restart({})
  return store.all()
end

local function bodies(list)
  local out = {}
  for i, c in ipairs(list) do out[i] = c.body end
  return table.concat(out, ',')
end

local function write_bytes(path, data)
  local fh = io.open(path, 'wb')
  assert.truthy(fh, 'opened ' .. path)
  fh:write(data)
  fh:close()
end

assert.run_test('a segment from a newer version is refused, not shown empty', function()
  local log = require('quickfix-review.log')
  assert.equals(log.VERSION, 3, 'the journal format is v3')
  reset()
  add_at(1)
  local store
  qf, store = restart({})
  local seg = test_helper.segment_path(1)
  local lines = vim.fn.readfile(seg, 'b')
  local header = vim.json.decode(lines[1])
  assert.equals(header.v, 3, 'new segments are v3')
  header.v = 4
  lines[1] = vim.json.encode(header)
  vim.fn.writefile(lines, seg, 'b')
  local bytes = read_bytes(seg)
  local calls = capture_notify(function()
    qf, store = restart({})
    store.all()
    assert.falsy(store.add({ filename = abs, lnum = 2, kind = 'note', body = 'x' }), 'add refused')
  end)
  local errors = mentioning(calls, 'newer version')
  assert.truthy(#errors >= 1, 'an error: ' .. vim.inspect(calls))
  assert.equals(errors[1].level, vim.log.levels.ERROR, 'an ERROR')
  assert.truthy(errors[1].msg:find('upgrade', 1, true), 'says to upgrade')
  assert.equals(read_bytes(seg), bytes, 'the segment is unchanged')
  assert.length(segs(), 1, 'no segment added')
end)

assert.run_test('a new segment that cannot be read is an error, not another journal', function()
  reset()
  add_at(1)
  local store
  qf, store = restart({})
  assert.length(store.all(), 1, 'loaded')
  local header = vim.json.decode(vim.fn.readfile(test_helper.segment_path(1))[1])
  header.seg = 2
  local seg2 = test_helper.segment_path(2)
  vim.fn.writefile({ vim.json.encode(header) }, seg2, 'b')
  local original = uv.fs_open
  local calls = capture_notify(function()
    uv.fs_open = function(path, ...)
      if path == seg2 then return nil, 'EACCES: permission denied', 'EACCES' end
      return original(path, ...)
    end
    local ok, err = pcall(store.all)
    uv.fs_open = original
    if not ok then error(err, 0) end
  end)
  local errors = mentioning(calls, 'Could not read ' .. seg2)
  assert.truthy(#errors >= 1, 'the read error is shown: ' .. vim.inspect(calls))
  assert.length(mentioning(calls, 'another journal'), 0, 'not taken for another journal')
  os.remove(seg2)
end)

-- test_helper.rewrite_before, on scratch files and file.read
local function scratch(bytes)
  local path = vim.fn.tempname()
  local fh = io.open(path, 'wb')
  assert.truthy(fh, 'scratch file opened')
  fh:write(bytes)
  fh:close()
  return path
end

-- The bytes file.read gives for `path`, and the stat
local function read_data(file, path)
  local snap, err = file.read(path)
  if not snap then error(err, 0) end
  return snap.data, snap.stat
end

assert.run_test('rewrite_before fires on the nth call', function()
  local file = require('quickfix-review.file')
  local path = scratch('old bytes\n')
  local ino = uv.fs_stat(path).ino
  local h = test_helper.rewrite_before(file, 'read', path, path, 'new bytes, longer\n', 2)
  local ok, err = pcall(function()
    assert.equals((read_data(file, path)), 'old bytes\n', '1st call reads the old bytes')
    assert.falsy(h.fired, 'not fired after the 1st call')
    local data, st = read_data(file, path)
    assert.equals(data, 'new bytes, longer\n', '2nd call reads the new bytes')
    assert.truthy(st, 'the stat is returned too')
    assert.truthy(h.fired, 'fired after the 2nd call')
    assert.equals(uv.fs_stat(path).ino, ino, 'the inode number is unchanged')
    assert.equals((read_data(file, path)), 'new bytes, longer\n', 'later calls do not rewrite')
  end)
  h.restore()
  os.remove(path)
  if not ok then error(err, 0) end
end)

assert.run_test('rewrite_before ignores other paths and restores', function()
  local file_mod = require('quickfix-review.file')
  local original = file_mod.read
  local on = scratch('on\n')
  local file = scratch('file old\n')
  local other = scratch('other\n')
  local h = test_helper.rewrite_before(file_mod, 'read', on, file, 'file new\n')
  local ok, err = pcall(function()
    assert.equals((read_data(file_mod, other)), 'other\n', 'another file reads unchanged')
    assert.equals((read_data(file_mod, file)), 'file old\n', 'a call on file itself does not fire')
    assert.falsy(h.fired, 'not fired by other paths')
    assert.equals((read_data(file_mod, on)), 'on\n', 'the call on on reads on')
    assert.truthy(h.fired, 'fired by the call on on')
    assert.equals(read_bytes(file), 'file new\n', 'file is rewritten')
  end)
  h.restore()
  h.restore()
  for _, p in ipairs({ on, file, other }) do os.remove(p) end
  if not ok then error(err, 0) end
  assert.equals(file_mod.read, original, 'restore() puts the original back')
end)

assert.run_test('rewrite_before shrinks a file', function()
  local file = require('quickfix-review.file')
  local path = scratch('a much longer original content\n')
  local h = test_helper.rewrite_before(file, 'read', path, path, 'short\n')
  local ok, data = pcall(read_data, file, path)
  h.restore()
  os.remove(path)
  if not ok then error(data, 0) end
  assert.equals(data, 'short\n', 'exactly the new bytes, nothing of the old tail')
end)

assert.run_test('rewrite_before on a missing file raises and creates nothing', function()
  local file_mod = require('quickfix-review.file')
  local on = scratch('on\n')
  local file = vim.fn.tempname()
  local h = test_helper.rewrite_before(file_mod, 'read', on, file, 'bytes\n')
  local ok, err = pcall(read_data, file_mod, on)
  h.restore()
  os.remove(on)
  assert.falsy(ok, 'the call raises')
  assert.truthy(tostring(err):find('rewrite_before: could not rewrite ' .. file, 1, true),
    'names the file: ' .. tostring(err))
  assert.falsy(uv.fs_stat(file), 'file still does not exist')
end)

-- Rewrite `path` in place (same inode) with `bytes`
local function rewrite_in_place(path, bytes)
  local fd = uv.fs_open(path, 'r+', 438)
  assert.truthy(fd, 'opened ' .. path)
  assert.truthy(uv.fs_ftruncate(fd, 0), 'truncated')
  assert.equals(uv.fs_write(fd, bytes, 0), #bytes, 'written')
  uv.fs_close(fd)
end

-- Start-up: what a load, and the replays of migrate and adopt, get from the
-- journal

-- A comment record, as another Neovim writes it
local function fixture_record(id, body)
  return { id = id, filename = 'a.lua', kind = 'note', body = body, lnum = 1, end_lnum = 1 }
end

-- A two-segment journal, hand-written with fixed ids, eids and ts, in a
-- scratch dir; returns the dir
local function fixture_journal()
  local log = require('quickfix-review.log')
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local function line(ev) return vim.json.encode(ev) .. '\n' end
  local function ev(op, eid, fields)
    return line(vim.tbl_extend('force', { op = op, eid = eid, ts = 1700000000000 }, fields))
  end
  write_bytes(dir .. '/000001.jsonl', line(log.segment_header('fixture', 1))
    .. ev('add', 'e1', { comment = fixture_record('a', 'alpha') })
    .. ev('add', 'e2', { comment = fixture_record('b', 'beta') })
    .. ev('add', 'e3', { comment = fixture_record('c', 'gamma') })
    .. ev('delete', 'e4', { id = 'b' }))
  write_bytes(dir .. '/000002.jsonl', line(log.segment_header('fixture', 2))
    .. ev('update', 'e5', { id = 'a', set = { body = 'ALPHA' } })
    .. ev('add', 'e6', { comment = fixture_record('d', 'delta') }))
  return dir
end

-- What a replay returned, printed: its state's comments, trash and
-- removals
local function replayed(r)
  local function keys(t)
    local out = vim.tbl_keys(t)
    table.sort(out)
    return out
  end
  local removed = {}
  for i, x in ipairs(r.state.removed) do removed[i] = x.id .. ':' .. x.op .. ':' .. x.eid end
  return vim.inspect({
    comments = bodies(r.state.comments), trash = keys(r.state.trash), removed = removed,
  })
end

assert.run_test('a replay of a journal returns the same state as a fixture', function()
  local journal = require('quickfix-review.store.journal')
  local dir = fixture_journal()
  local ok, err = pcall(function()
    local r, rerr = journal.replay(dir)
    assert.truthy(r, 'replayed: ' .. tostring(rerr))
    assert.equals(replayed(r), vim.inspect({
      comments = 'ALPHA,gamma,delta', trash = { 'b' }, removed = { 'b:delete:e4' },
    }), 'replayed')
  end)
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- Simulate reopening Neovim (no flush) with install() run after the
-- modules are cleared and before setup, which loads the review: install
-- wraps the fresh modules and returns a function undoing that. Returns
-- pcall's results of setup and fn(store).
local function start_with(install, fn)
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  local undo = install()
  local ok, got = pcall(function()
    qf = require('quickfix-review')
    qf.setup({ storage_file = storage_file })
    return fn(require('quickfix-review.store'))
  end)
  undo()
  return ok, got
end

assert.run_test('a sealed segment rewritten at start-up: the new comments show, now and after a restart', function()
  reset({ segment_max_bytes = 1 })
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one, sealing 1')
  assert.length(segs(), 2, 'segment 1 sealed')
  local seg1 = test_helper.segment_path(1)
  local before = read_bytes(seg1)
  local at = before:find('"body":"one"', 1, true)
  assert.truthy(at and #before - at < 256, 'precondition: "one" is within the last 256 bytes of segment 1')
  local swapped = before:gsub('"body":"one"', '"body":"ONE"')
  local h
  local ok, shown = start_with(function()
    h = test_helper.rewrite_before(require('quickfix-review.file'), 'read', seg1, seg1, swapped, 3)
    return h.restore
  end, function(s)
    -- What the load put in memory, before any later sync could load again
    local loaded = bodies(require('quickfix-review.store.journal').comments())
    return { loaded = loaded, shown = bodies(s.all()) }
  end)
  if not ok then error(shown, 0) end
  assert.truthy(h.fired, 'segment 1 rewritten before its 3rd read')
  assert.equals(shown.loaded, 'ONE', 'the load holds the new comment')
  assert.equals(shown.shown, 'ONE', 'the new comment shows')
  qf, store = restart({})
  assert.equals(bodies(store.all()), 'ONE', 'still after a restart')
end)

-- A body long enough that a comment before it is more than 256 bytes
-- (reader.TAIL_BYTES) from the end of its segment
local LONG = string.rep('x', 300)

-- A review whose segment 1 holds "one" and then LONG, so "one" is more
-- than 256 bytes back; returns the store, the path of segment 1 and its
-- bytes with "one" rewritten as "ONE"
local function one_far_back(opts)
  reset(opts)
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = LONG }), 'added a long one')
  local seg1 = test_helper.segment_path(1)
  local before = read_bytes(seg1)
  local at = before:find('"body":"one"', 1, true)
  assert.truthy(at and #before - at > 256, 'precondition: "one" is more than 256 bytes before the end')
  local swapped = before:gsub('"body":"one"', '"body":"ONE"')
  return store, seg1, swapped
end

assert.run_test('Reproduction: a rewrite more than 256 bytes back before the move-on: the new comments show', function()
  -- Measured, so segment 1 seals on the long comment, not before it
  reset()
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'measured')
  local limit = #read_bytes(test_helper.segment_path(1)) + 50
  reset({ segment_max_bytes = limit })
  store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  assert.length(segs(), 1, 'not sealed yet')
  assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = LONG }), 'added a long one, sealing 1')
  assert.length(segs(), 2, 'segment 1 sealed')
  local seg1 = test_helper.segment_path(1)
  local before = read_bytes(seg1)
  local at = before:find('"body":"one"', 1, true)
  assert.truthy(at and #before - at > 256, 'precondition: "one" is more than 256 bytes before the end of segment 1')
  local swapped = before:gsub('"body":"one"', '"body":"ONE"')
  local h
  local ok, shown = start_with(function()
    h = test_helper.rewrite_before(require('quickfix-review.file'), 'read', seg1, seg1, swapped, 3)
    return h.restore
  end, function(s)
    local loaded = bodies(require('quickfix-review.store.journal').comments())
    return { loaded = loaded, shown = bodies(s.all()) }
  end)
  if not ok then error(shown, 0) end
  assert.truthy(h.fired, 'segment 1 rewritten before its 3rd read')
  assert.equals(shown.loaded, 'ONE,' .. LONG, 'the load holds the new comment')
  assert.equals(shown.shown, 'ONE,' .. LONG, 'the new comment shows')
  qf, store = restart({})
  assert.equals(bodies(store.all()), 'ONE,' .. LONG, 'still after a restart')
end)

assert.run_test('sealing after a rewrite more than 256 bytes back warns of nothing, and the next sync shows the new comments', function()
  local store, seg1, swapped = one_far_back()
  rewrite_in_place(seg1, swapped)
  require('quickfix-review.config').options.segment_max_bytes = 1
  local calls = capture_notify(function()
    assert.truthy(store.add({ filename = abs, lnum = 3, kind = 'note', body = 'three' }), 'added three')
  end)
  -- The read after the new segment was created is stale: the next sync
  -- loads the review again, so there is nothing to warn about
  assert.length(mentioning(calls, 'could not seal'), 0, 'no WARN: ' .. vim.inspect(calls))
  assert.truthy(vim.uv.fs_stat((seg1:gsub('000001', '000002'))), 'segment 1 sealed')
  require('quickfix-review.config').options.segment_max_bytes = 4 * 1024 * 1024
  local list
  capture_notify(function()
    require('quickfix-review.store.sync').sync_data()
    list = store.all()
  end)
  assert.equals(bodies(list), 'ONE,' .. LONG .. ',three', 'the next sync shows the rewritten comments')
end)

assert.run_test('a stale try is dropped: a replay holds each comment once', function()
  local journal = require('quickfix-review.store.journal')
  local reader = require('quickfix-review.store.reader')
  local dir = fixture_journal()
  local original = reader.read
  local reads = 0
  reader.read = function(...)
    reads = reads + 1
    if reads == 1 then return 'stale' end
    return original(...)
  end
  local ok, err = pcall(function()
    local r, rerr = journal.replay(dir)
    assert.truthy(r, 'replayed: ' .. tostring(rerr))
    assert.equals(reads, 2, 'a stale try, then one that read')
    assert.equals(replayed(r), vim.inspect({
      comments = 'ALPHA,gamma,delta', trash = { 'b' }, removed = { 'b:delete:e4' },
    }), 'each comment once')
  end)
  reader.read = original
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- Properties of a sync over generated histories (test/gen_journal.lua): the
-- steps another Neovim and git take on the journal, with this instance
-- syncing between them where the seed says

local gen = dofile(test_helper.root .. '/test/gen_journal.lua')

-- `list` (comment records), every field of each, printed
local function shape(list) return vim.inspect(list) end

-- The comments in memory, as shape prints them
local function in_memory() return shape(require('quickfix-review.store.journal').comments()) end

-- A fresh instance with no review on disk, for a history to write
local function fresh_review()
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  qf = restart(nil)
end

-- One sync of this instance, with no Lua error: ok, err, and how many times
-- it loaded the review again (migrate.open, which a sync calls only when
-- what it read is stale)
local function sync_once()
  local migrate = require('quickfix-review.store.migrate')
  local original = migrate.open
  local reloads = 0
  migrate.open = function(...)
    reloads = reloads + 1
    return original(...)
  end
  local ok, res, err
  capture_notify(function()
    ok, res, err = pcall(require('quickfix-review.store.sync').sync_data)
  end)
  migrate.open = original
  if not ok then error('a sync raised: ' .. tostring(res), 0) end
  return res, err, reloads
end

-- Run `steps` on the review's events dir, syncing after each step where
-- `rng` says (always with every = true); after_sync(i) runs after each
local function run_syncing(steps, rng, every, after_sync)
  for i, step in ipairs(steps) do
    step.run(events)
    if every or rng:int(1, 2) == 1 then
      sync_once()
      if after_sync then after_sync(i) end
    end
  end
end

-- Sync up to twice; returns whether the comments in memory then are the
-- oracle's, and both printed
local function settles()
  local want = shape(gen.oracle(events))
  local got
  for _ = 1, 2 do
    sync_once()
    got = in_memory()
    if got == want then return true, got, want end
  end
  return false, got, want
end

local NEOVIM_ONLY = { kinds = gen.KINDS.neovim }

assert.run_test('property: it settles: without git steps, at most two syncs reach the oracle\'s comments', function()
  gen.check('it settles', function(seed)
    fresh_review()
    run_syncing(gen.history(seed, NEOVIM_ONLY), gen.rng(seed * 31 + 1))
    local ok, got, want = settles()
    if not ok then error('in memory ' .. got .. '\nthe oracle ' .. want, 0) end
  end, NEOVIM_ONLY)
end)

assert.run_test('property: no needless reload: a sync with no outside change since the last does not reload', function()
  gen.check('no needless reload', function(seed)
    fresh_review()
    run_syncing(gen.history(seed), gen.rng(seed * 31 + 2), false, function(i)
      local ok = sync_once()
      if not ok then return end
      local _, _, reloads = sync_once()
      if reloads ~= 0 then error(string.format('after step %d, a sync with nothing new reloaded', i), 0) end
    end)
  end)
end)

assert.run_test('property: after a rewrite in place anywhere before the read position, a quit and a restart show the oracle\'s comments', function()
  local kinds = vim.list_extend(vim.list_extend({}, gen.KINDS.neovim), gen.KINDS.git)
  table.insert(kinds, 'rewrite_back')
  local opts = { kinds = kinds }
  gen.check('rewrite back', function(seed)
    fresh_review()
    run_syncing(gen.history(seed, opts), gen.rng(seed * 31 + 3))
    capture_notify(function() restart() end)
    local want = shape(gen.oracle(events))
    if in_memory() ~= want then error('after a restart ' .. in_memory() .. '\nthe oracle ' .. want, 0) end
  end, opts)
end)

assert.run_test('leftover checkpoint files: a review over two segments loads the same comments as without them', function()
  reset()
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  local _, store2 = restart({ segment_max_bytes = 1 })
  assert.truthy(store2.add({ filename = abs, lnum = 2, kind = 'note', body = 'two' }), 'added two')
  assert.length(segs(), 2, 'two segments')
  test_helper.plant_checkpoints(checkpoints, events)
  _, store2 = restart({})
  assert.truthy(store2.add({ filename = abs, lnum = 3, kind = 'note', body = 'three' }), 'added three')
  _, store2 = restart({})
  local with = vim.inspect(store2.all())
  assert.length(store2.all(), 3, 'three comments with the leftover files')
  vim.fn.delete(checkpoints, 'rf')
  _, store2 = restart({})
  assert.equals(vim.inspect(store2.all()), with, 'the same comments with the dir deleted')
end)

assert.run_test('leftover checkpoint files are never touched: adds past 500 events, a seal and a quit', function()
  reset()
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  assert.falsy(uv.fs_stat(checkpoints), 'a fresh review has no checkpoints dir')
  test_helper.plant_checkpoints(checkpoints, events)
  local function listing()
    local out = {}
    for _, name in ipairs(vim.fn.readdir(checkpoints)) do
      local st = uv.fs_stat(checkpoints .. '/' .. name)
      table.insert(out, string.format('%s %d %d.%d', name, st.size, st.mtime.sec, st.mtime.nsec))
    end
    return table.concat(out, '\n')
  end
  local before = listing()
  _, store = restart({})
  for i = 1, 510 do
    assert.truthy(store.add({ filename = abs, lnum = 1 + i % 5, kind = 'note', body = 'n' .. i }), 'added ' .. i)
  end
  require('quickfix-review.config').options.segment_max_bytes = 1
  assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = 'sealing' }), 'added, sealing')
  assert.length(segs(), 2, 'sealed')
  vim.api.nvim_exec_autocmds('VimLeavePre', {})
  _, store = restart({})
  assert.length(store.all(), 512, 'every comment')
  assert.equals(listing(), before, 'the leftover files keep their names, sizes and mtimes')
end)

assert.run_test('leftover checkpoint from a capped version: the oldest of 1500 deletions is restored from the journal', function()
  reset()
  local store = require('quickfix-review.store')
  for i = 1, 1500 do
    assert.truthy(store.add({ filename = abs, lnum = 1 + i % 5, kind = 'note', body = 'd' .. i }), 'added ' .. i)
  end
  local ids = {}
  for i, c in ipairs(store.all()) do ids[i] = c.id end
  assert.length(ids, 1500, 'every comment added')
  for _, id in ipairs(ids) do assert.truthy(store.remove(id), 'deleted ' .. id) end
  -- Its state holds an empty trash, as a capped version's left nothing old
  local planted = test_helper.plant_checkpoints(checkpoints, events)
  local function bytes(path)
    local fh = io.open(path, 'rb')
    if not fh then error('cannot open ' .. path) end
    local data = fh:read('*a')
    fh:close()
    return data
  end
  local before = bytes(planted.valid)
  _, store = restart({})
  assert.length(store.trash_list(), 1500, 'every deletion in the trash')
  local res = store.restore({ ids[1] })
  assert.equals(res.restored, 1, 'the oldest restored')
  assert.truthy(store.get(ids[1]), 'the oldest is live')
  assert.equals(bytes(planted.valid), before, 'the leftover checkpoint is untouched')
end)

-- An fs that sends every path under `from` to `to` (on disk), and every
-- other path to the disk unchanged
local function remapping_fs(from, to)
  local disk = require('quickfix-review.file').disk
  local function map(p)
    if type(p) == 'string' and (p == from or p:sub(1, #from + 1) == from .. '/') then
      return to .. p:sub(#from + 1)
    end
    return p
  end
  local fs = {}
  for name, f in pairs(disk) do
    if name == 'write' then
      fs[name] = f
    else
      fs[name] = function(...)
        local args = vim.F.pack_len(...)
        for i = 1, args.n do args[i] = map(args[i]) end
        return f(unpack(args, 1, args.n))
      end
    end
  end
  return fs
end

assert.run_test('adds, seals and restarts through a path-remapping fs land only in the mapped dir', function()
  local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
  local journal = require('quickfix-review.store.journal')
  local location = require('quickfix-review.store.location')
  local segment = require('quickfix-review.store.segment')
  local log = require('quickfix-review.log')
  local config = require('quickfix-review.config')
  local saved_max = config.options.segment_max_bytes

  -- The steps of seed `seed`: { kind = 'add', n, max } or { kind = 'restart' }
  local function steps(seed)
    local rng = gen.rng(seed)
    local out = {}
    for _ = 1, 8 do
      if rng:int(1, 4) == 1 then
        table.insert(out, { kind = 'restart' })
      else
        table.insert(out, { kind = 'add', n = rng:int(1, 3), max = rng:pick({ 1, 400, 4096 }) })
      end
    end
    return out
  end

  local function run(seed, loc, fs)
    local counter = 0
    local function sync()
      if journal.key() ~= loc.events or journal.mode() ~= 'v3' then
        journal.switch(loc)
        if location.has_review(loc, fs) then assert.truthy(journal.load(loc, fs), 'loaded') end
      else
        local ok, err, _, stale = journal.read_tail(loc)
        assert.truthy(ok, tostring(err))
        if stale then
          journal.switch(loc)
          assert.truthy(journal.load(loc, fs), 'reloaded')
        end
      end
    end
    journal.switch(nil)
    for _, step in ipairs(steps(seed)) do
      if step.kind == 'restart' then
        journal.switch(nil)
      else
        config.options.segment_max_bytes = step.max
        local got, err = journal.locked(loc, function()
          sync()
          if journal.mode() == nil then
            assert.truthy(journal.create(loc, fs), 'created')
            sync()
          end
          local events = {}
          for i = 1, step.n do
            counter = counter + 1
            events[i] = {
              op = 'add', eid = 'remap-' .. counter, ts = 1700000000000 + counter,
              comment = { id = string.format('%016x', counter), filename = 'a.lua', kind = 'NOTE',
                body = 'comment ' .. counter, lnum = counter, end_lnum = counter },
            }
          end
          local wrote, werr = journal.append(loc, events, fs)
          assert.truthy(wrote, tostring(werr))
          sync()
          journal.seal_if_due(loc, fs)
        end, fs)
        assert.truthy(got, tostring(err))
      end
    end
    journal.switch(nil)
    sync()
    return vim.deepcopy(journal.comments())
  end

  -- The events of each segment in `events` (on disk), headers without
  -- their journal_id
  local function segments_in(events)
    local out = {}
    for _, n in ipairs(segment.list(events)) do
      local r = log.read(segment.path(events, n))
      assert.truthy(r, 'segment ' .. n .. ' read')
      local h = vim.deepcopy(r.header)
      h.journal_id = nil
      table.insert(out, { n = n, header = h, events = r.events })
    end
    return out
  end

  local ok, err = pcall(gen.check, 'remapped fs', function(seed)
    local base = vim.fn.tempname()
    local plain, mapped, named = base .. '/plain/.quickfix-review', base .. '/mapped', base .. '/named/.quickfix-review'
    vim.fn.mkdir(base .. '/plain', 'p')
    vim.fn.mkdir(mapped, 'p')
    local want = run(seed, location.repo_location(plain), nil)
    local got = run(seed, location.repo_location(named), remapping_fs(named, mapped))
    assert.equals(vim.inspect(got), vim.inspect(want), 'the same comments')
    assert.truthy(#want > 0, 'comments were added')
    assert.equals(vim.inspect(segments_in(mapped .. '/events')), vim.inspect(segments_in(plain .. '/events')),
      'the same segments')
    assert.falsy(uv.fs_stat(base .. '/named'), 'nothing at the unmapped path')
    vim.fn.delete(base, 'rf')
  end, { listing = function(seed) return vim.inspect(steps(seed)) end })
  config.options.segment_max_bytes = saved_max
  journal.switch(nil)
  if not ok then error(err, 0) end
end)

test_helper.remove_storage()
qf = restart({})
test_helper.cleanup_test_environment()

return assert
