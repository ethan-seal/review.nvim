-- Tests for the v3 journal's segments and checkpoints (docs/journal.md):
-- sealing a full segment, checkpoint GC, loading from (or without)
-- checkpoints, history across segments, and snapshot GC over segments
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning journal segment and checkpoint tests...')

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

-- Simulate quitting and reopening Neovim with these options. Quitting
-- writes a checkpoint, unless no_flush.
local function restart(opts, no_flush)
  if not no_flush and package.loaded['quickfix-review.store'] then
    package.loaded['quickfix-review.store'].flush()
  end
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
  qf, _ = restart(opts, true)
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

assert.run_test('defaults: 4 MiB segments, a checkpoint every 500 events, 2 kept; nothing seals below', function()
  local config = require('quickfix-review.config')
  assert.equals(config.defaults.segment_max_bytes, 4 * 1024 * 1024, 'segment_max_bytes')
  assert.equals(config.defaults.checkpoint_every, 500, 'checkpoint_every')
  assert.equals(config.defaults.checkpoint_keep, 2, 'checkpoint_keep')
  reset()
  for l = 1, 3 do add_at(l) end
  assert.length(segs(), 1, 'one segment')
  assert.equals(test_helper.log_records(test_helper.events_path())[1].op, 'header', 'it starts with its header')
end)

assert.run_test('log_max_bytes is an alias of segment_max_bytes; log_retention_days is ignored, each noted once', function()
  local calls = capture_notify(function()
    restart({ log_max_bytes = 1234, log_retention_days = 3 }, true)
  end)
  local config = require('quickfix-review.config')
  assert.equals(config.options.segment_max_bytes, 1234, 'the alias applies')
  assert.length(mentioning(calls, 'log_max_bytes is deprecated'), 1, 'a deprecation note')
  assert.length(mentioning(calls, 'log_retention_days is ignored'), 1, 'retention is ignored')
  calls = capture_notify(function()
    restart({ segment_max_bytes = -1, checkpoint_every = 'x', checkpoint_keep = 0 }, true)
  end)
  config = require('quickfix-review.config')
  assert.length(calls, 3, 'three warnings: ' .. vim.inspect(calls))
  assert.equals(config.options.segment_max_bytes, config.defaults.segment_max_bytes, 'bad size: default')
  assert.equals(config.options.checkpoint_every, 500, 'bad every: default')
  assert.equals(config.options.checkpoint_keep, 2, 'bad keep: default')
  restart({}, true)
end)

assert.run_test('sealing: N+1 holds only its header, N.refs exists, a checkpoint at (N+1, header end)', function()
  reset()
  local store = require('quickfix-review.store')
  local snapshots = require('quickfix-review.snapshots')
  local sha = snapshots.put({ 'line 1' })
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one',
    anchor = { sha = sha, lnum = 1, end_lnum = 1 } }), 'added')
  local before = inodes()
  local seg1 = read_bytes(test_helper.segment_path(1))
  local ids = ids_of(store.all())

  local store2
  qf, store2 = restart({ segment_max_bytes = 1 }, true)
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
  local refs_doc = vim.json.decode(read_bytes(events .. '/000001.refs'))
  assert.equals(refs_doc.sha, vim.fn.sha256(s1), 'segment 1\'s refs carry its hash')
  assert.truthy(vim.tbl_contains(refs_doc.refs, sha), 'segment 1\'s refs name its snapshot: ' .. vim.inspect(refs_doc))
  local cp = checkpoints .. '/' .. string.format('%06d-%012d.json', 2, #s2)
  assert.truthy(uv.fs_stat(cp) ~= nil, 'a checkpoint at the end of segment 2\'s header: ' ..
    vim.inspect(test_helper.checkpoint_files()))
  local doc = vim.json.decode(read_bytes(cp))
  assert.equals(doc.seg, 2, 'its seg')
  assert.equals(doc.offset, #s2, 'its offset')
  assert.equals(doc.state.index, nil, 'no index in it')
  assert.length(doc.state.comments, 2, 'both comments')

  -- The next change lands in segment 2 (and seals it)
  assert.truthy(store2.add({ filename = abs, lnum = 3, kind = 'note', body = 'three' }), 'added')
  assert.equals(uv.fs_stat(test_helper.segment_path(1)).ino, before[1], 'segment 1 still the same file')
  assert.equals(read_bytes(test_helper.segment_path(1)), s1, 'and no longer written')
  assert.length(test_helper.log_ops(test_helper.segment_path(2), 'add'), 1, 'the add went to segment 2')
  local _, store3 = restart({}, true)
  assert.equals(ids_of(store3.all()), ids_of(store2.all()), 'the same after a restart')
  assert.truthy(ids_of(store3.all()):find(ids, 1, true) == 1, 'the first comment first')
  assert.length(test_helper.saved(), 3, 'three comments replayed from the segments')
end)

assert.run_test('checkpoint GC: 5 writes leave 2; temp, corrupt, foreign and past-EOF files are deleted', function()
  reset()
  local store
  qf, store = restart({}, true)
  add_at(1)
  local header = vim.json.decode(vim.fn.readfile(test_helper.segment_path(1))[1])
  vim.fn.mkdir(checkpoints, 'p')
  local size = uv.fs_stat(test_helper.segment_path(1)).size
  local planted = {
    tmp = checkpoints .. '/000001-000000000001.json.tmp.99999',
    corrupt = checkpoints .. '/000009-000000000001.json',
    foreign = checkpoints .. '/000008-000000000001.json',
    past = checkpoints .. '/000007-000000000001.json',
  }
  vim.fn.writefile({ '{"v":3,' }, planted.tmp)
  vim.fn.writefile({ 'not json' }, planted.corrupt)
  vim.fn.writefile({ vim.json.encode({ v = 3, state_v = require('quickfix-review.reduce').STATE_VERSION,
    journal_id = 'ffffffffffffffff', seg = 1, offset = size, lines = 2,
    state = { comments = {}, trash = vim.empty_dict(), removed = {} }, imports = {}, refs = {} }) }, planted.foreign)
  vim.fn.writefile({ vim.json.encode({ v = 3, state_v = require('quickfix-review.reduce').STATE_VERSION,
    journal_id = header.journal_id, seg = 7, offset = 1, lines = 1,
    state = { comments = {}, trash = vim.empty_dict(), removed = {} }, imports = {}, refs = {} }) }, planted.past)
  for i = 1, 5 do
    add_at(i)
    local ok = require('quickfix-review.store.journal').write_checkpoint(require('quickfix-review.store.location').resolve())
    assert.truthy(ok, 'checkpoint ' .. i .. ' written')
  end
  local files = test_helper.checkpoint_files()
  assert.length(files, 2, 'two kept: ' .. vim.inspect(files))
  for what, p in pairs(planted) do
    assert.falsy(uv.fs_stat(p), what .. ' deleted')
  end
  -- The newest two, both of this journal
  local last = uv.fs_stat(test_helper.segment_path(1)).size
  assert.equals(vim.fn.fnamemodify(files[1], ':t'), string.format('%06d-%012d.json', 1, last), 'the newest')
  assert.equals(#store.all(), 6, 'the review is intact')
end)

assert.run_test('history reads back across segments', function()
  reset()
  local store
  qf, store = restart({ segment_max_bytes = 1 }, true)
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

assert.run_test('two Neovims appending while sealing lose and duplicate nothing', function()
  local file = vim.fn.tempname() .. '-sealing.json'
  local script = vim.fn.tempname() .. '-writer.lua'
  vim.fn.writefile({
    'local who = ...',
    string.format('require("quickfix-review").setup({ storage_file = %q, segment_max_bytes = 3000,', file),
    '  checkpoint_every = 7 })',
    'local store = require("quickfix-review.store")',
    'local ok = 0',
    'for i = 1, 50 do',
    string.format('  if store.add({ filename = %q, lnum = 1, kind = "note",', abs),
    '    body = who .. " " .. i .. " " .. string.rep("x", 100) }) then ok = ok + 1 end',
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
  local one, two = writer('one'), writer('two')
  local r1, r2 = one:wait(60000), two:wait(60000)
  local ok, err = pcall(function()
    assert.equals(r1.code, 0, 'writer one exits cleanly: ' .. tostring(r1.stderr))
    assert.equals(r2.code, 0, 'writer two exits cleanly: ' .. tostring(r2.stderr))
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
    assert.equals(adds.one, 50, 'every add of writer one, once')
    assert.equals(adds.two, 50, 'every add of writer two, once')
    assert.length(test_helper.saved(test_helper.events_path(file)), 100, '100 live comments')
    local cps = test_helper.checkpoint_files(file)
    assert.truthy(#cps >= 1 and #cps <= 2, 'at most 2 checkpoints: ' .. #cps)
    assert.length(vim.fn.glob(test_helper.checkpoints_path(file) .. '/*.tmp.*', true, true), 0, 'no temp file')
    assert.falsy(require('quickfix-review.store.lock').held(test_helper.flock_path(file)), 'no lock left behind')
  end)
  test_helper.remove_storage(file)
  os.remove(script)
  if not ok then error(err, 0) end
end)

assert.run_test('snapshot GC reads sealed segments\' .refs, not the segments, under the lock and keeps what any segment names', function()
  reset()
  local store = require('quickfix-review.store')
  local snapshots = require('quickfix-review.snapshots')
  local day_ago = os.time() - 25 * 3600
  local snap_dir = storage_file .. '.snapshots'
  local function path(sha) return snap_dir .. '/' .. sha end

  local named = snapshots.put({ 'named' })
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'n',
    anchor = { sha = named, lnum = 1, end_lnum = 1 } }), 'added')
  assert.equals(store.remove(store.all()[1].id), 1, 'deleted: only segment 1 names it')
  qf, store = restart({ segment_max_bytes = 1 }, true)
  add_at(2)
  add_at(3)
  assert.truthy(#segs() >= 3, 'sealed')
  local old = snapshots.put({ 'old' })
  for _, sha in ipairs({ named, old }) do uv.fs_utime(path(sha), day_ago, day_ago) end

  local lock = require('quickfix-review.store.lock')
  local original_lock, original_open = lock.with_lock, io.open
  local in_lock, opened = false, {}
  lock.with_lock = function(loc, fn)
    return original_lock(loc, function(...)
      in_lock = true
      local res = vim.F.pack_len(pcall(fn, ...))
      in_lock = false
      if not res[1] then error(res[2], 0) end
      return unpack(res, 2, res.n)
    end)
  end
  io.open = function(file, ...)
    if in_lock then table.insert(opened, vim.fn.fnamemodify(file, ':p')) end
    return original_open(file, ...)
  end
  local ok, removed = pcall(store.gc_snapshots)
  lock.with_lock, io.open = original_lock, original_open
  assert.truthy(ok, 'gc ran: ' .. tostring(removed))
  assert.equals(removed, 1, 'one snapshot collected')
  assert.falsy(uv.fs_stat(path(old)), 'unreferenced old deleted')
  assert.truthy(uv.fs_stat(path(named)), 'named by sealed segment 1: kept')
  local under_lock = {}
  for _, f in ipairs(opened) do under_lock[f] = true end
  local list = segs()
  assert.truthy(under_lock[vim.fn.fnamemodify(list[#list].path, ':p')], 'the active segment is read under the lock')
  for i = 1, #list - 1 do
    assert.falsy(under_lock[vim.fn.fnamemodify(list[i].path, ':p')], 'not read under the lock: ' .. list[i].path)
  end
end)

assert.run_test('snapshot GC rebuilds missing .refs from their segments and keeps what they name', function()
  reset()
  local store = require('quickfix-review.store')
  local snapshots = require('quickfix-review.snapshots')
  local day_ago = os.time() - 25 * 3600
  local snap_dir = storage_file .. '.snapshots'
  local function path(sha) return snap_dir .. '/' .. sha end

  local named = snapshots.put({ 'named in segment 1' })
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'n',
    anchor = { sha = named, lnum = 1, end_lnum = 1 } }), 'added')
  assert.equals(store.remove(store.all()[1].id), 1, 'deleted: only segment 1 names it')
  qf, store = restart({ segment_max_bytes = 1 }, true)
  add_at(2)
  add_at(3)
  local list = segs()
  assert.truthy(#list >= 3, 'sealed')
  for _, f in ipairs(vim.fn.glob(events .. '/*.refs', true, true)) do os.remove(f) end
  assert.length(vim.fn.glob(events .. '/*.refs', true, true), 0, 'every .refs deleted')
  local old = snapshots.put({ 'old' })
  for _, sha in ipairs({ named, old }) do uv.fs_utime(path(sha), day_ago, day_ago) end

  assert.equals(store.gc_snapshots({ force = true }), 1, 'only the unreferenced one collected')
  assert.falsy(uv.fs_stat(path(old)), 'unreferenced old deleted')
  assert.truthy(uv.fs_stat(path(named)), 'named by sealed segment 1: kept')
  for i = 1, #list - 1 do
    local raw = read_bytes(require('quickfix-review.store.segment').refs_path(events, list[i].n))
    assert.truthy(raw, 'rebuilt: .refs of segment ' .. list[i].n)
    local doc = vim.json.decode(raw)
    assert.equals(doc.sha, vim.fn.sha256(read_bytes(list[i].path)), 'the segment\'s hash')
    assert.truthy(type(doc.refs) == 'table', 'a list')
    if list[i].n == 1 then assert.truthy(vim.tbl_contains(doc.refs, named), 'segment 1\'s names the snapshot') end
  end
  assert.falsy(uv.fs_stat(require('quickfix-review.store.segment').refs_path(events, list[#list].n)),
    'the active segment has no .refs')
end)

-- The comments shown after a full replay: every checkpoint deleted, then a
-- restart
local function full_replay()
  vim.fn.delete(checkpoints, 'rf')
  local store
  qf, store = restart({}, true)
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

local function journal_ref()
  local h = vim.json.decode(vim.split(read_bytes(test_helper.segment_path(1)), '\n', { plain = true })[1])
  return { events = events, journal_id = h.journal_id }
end

assert.run_test('snapshot GC rebuilds a .refs whose segment was replaced and keeps what the new bytes name', function()
  reset()
  local store = require('quickfix-review.store')
  local snapshots = require('quickfix-review.snapshots')
  local day_ago = os.time() - 25 * 3600
  local snap_dir = storage_file .. '.snapshots'
  local function path(sha) return snap_dir .. '/' .. sha end

  local a = snapshots.put({ 'named in the old segment 1' })
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'n',
    anchor = { sha = a, lnum = 1, end_lnum = 1 } }), 'added')
  assert.equals(store.remove(store.all()[1].id), 1, 'deleted: only segment 1 names it')
  qf, store = restart({ segment_max_bytes = 1 }, true)
  add_at(2)
  assert.truthy(#segs() >= 2, 'sealed')
  local refs_path = require('quickfix-review.store.segment').refs_path(events, 1)
  assert.truthy(vim.tbl_contains(vim.json.decode(read_bytes(refs_path)).refs, a), 'the .refs names A')
  local b = snapshots.put({ 'named in the new segment 1' })
  local seg = test_helper.segment_path(1)
  local before = read_bytes(seg)
  local replaced = before:gsub(a, b)
  assert.truthy(replaced ~= before and #replaced == #before, 'A\'s hash replaced by B\'s')
  os.remove(seg)
  write_bytes(seg, replaced)
  for _, sha in ipairs({ a, b }) do uv.fs_utime(path(sha), day_ago, day_ago) end

  store.gc_snapshots({ force = true })
  assert.truthy(uv.fs_stat(path(b)), 'B, named by the new bytes: kept')
  assert.falsy(uv.fs_stat(path(a)), 'A, named by no segment now: deleted')
  local doc = vim.json.decode(read_bytes(refs_path))
  assert.equals(doc.sha, vim.fn.sha256(replaced), 'the .refs is of the new bytes')
  assert.truthy(vim.tbl_contains(doc.refs, b), 'and names B')
  assert.falsy(vim.tbl_contains(doc.refs, a), 'not A')
end)

assert.run_test('snapshot GC rebuilds a .refs in the old list format', function()
  reset()
  local store = require('quickfix-review.store')
  local snapshots = require('quickfix-review.snapshots')
  local day_ago = os.time() - 25 * 3600
  local snap_dir = storage_file .. '.snapshots'
  local named = snapshots.put({ 'named' })
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'n',
    anchor = { sha = named, lnum = 1, end_lnum = 1 } }), 'added')
  assert.equals(store.remove(store.all()[1].id), 1, 'deleted: only segment 1 names it')
  qf, store = restart({ segment_max_bytes = 1 }, true)
  add_at(2)
  assert.truthy(#segs() >= 2, 'sealed')
  local refs_path = require('quickfix-review.store.segment').refs_path(events, 1)
  write_bytes(refs_path, vim.json.encode({ named }) .. '\n')
  uv.fs_utime(snap_dir .. '/' .. named, day_ago, day_ago)
  store.gc_snapshots({ force = true })
  assert.truthy(uv.fs_stat(snap_dir .. '/' .. named), 'named by segment 1: kept')
  local doc = vim.json.decode(read_bytes(refs_path))
  assert.truthy(type(doc) == 'table' and not vim.islist(doc), 'now an object')
  assert.equals(doc.sha, vim.fn.sha256(read_bytes(test_helper.segment_path(1))), 'with the segment\'s hash')
  assert.truthy(vim.tbl_contains(doc.refs, named), 'and its refs')
end)

assert.run_test('a segment from a newer version is refused, not shown empty', function()
  local log = require('quickfix-review.log')
  assert.equals(log.VERSION, 3, 'the journal format is v3')
  reset()
  add_at(1)
  local store
  qf, store = restart() -- a checkpoint for this journal
  local seg = test_helper.segment_path(1)
  local lines = vim.fn.readfile(seg, 'b')
  local header = vim.json.decode(lines[1])
  assert.equals(header.v, 3, 'new segments are v3')
  header.v = 4
  lines[1] = vim.json.encode(header)
  vim.fn.writefile(lines, seg, 'b')
  local bytes = read_bytes(seg)
  local calls = capture_notify(function()
    qf, store = restart({}, true)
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
  qf, store = restart()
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

-- test_helper.rewrite_before, on scratch files and segment.read_fd
local function scratch(bytes)
  local path = vim.fn.tempname()
  local fh = io.open(path, 'wb')
  assert.truthy(fh, 'scratch file opened')
  fh:write(bytes)
  fh:close()
  return path
end

assert.run_test('rewrite_before fires on the nth call', function()
  local segment = require('quickfix-review.store.segment')
  local path = scratch('old bytes\n')
  local ino = uv.fs_stat(path).ino
  local h = test_helper.rewrite_before(segment, 'read_fd', path, path, 'new bytes, longer\n', 2)
  local ok, err = pcall(function()
    assert.equals((segment.read_fd(path)), 'old bytes\n', '1st call reads the old bytes')
    assert.falsy(h.fired, 'not fired after the 1st call')
    local data, st = segment.read_fd(path)
    assert.equals(data, 'new bytes, longer\n', '2nd call reads the new bytes')
    assert.truthy(st, 'the stat is returned too')
    assert.truthy(h.fired, 'fired after the 2nd call')
    assert.equals(uv.fs_stat(path).ino, ino, 'the inode number is unchanged')
    assert.equals((segment.read_fd(path)), 'new bytes, longer\n', 'later calls do not rewrite')
  end)
  h.restore()
  os.remove(path)
  if not ok then error(err, 0) end
end)

assert.run_test('rewrite_before ignores other paths and restores', function()
  local segment = require('quickfix-review.store.segment')
  local original = segment.read_fd
  local on = scratch('on\n')
  local file = scratch('file old\n')
  local other = scratch('other\n')
  local h = test_helper.rewrite_before(segment, 'read_fd', on, file, 'file new\n')
  local ok, err = pcall(function()
    assert.equals((segment.read_fd(other)), 'other\n', 'another file reads unchanged')
    assert.equals((segment.read_fd(file)), 'file old\n', 'a call on file itself does not fire')
    assert.falsy(h.fired, 'not fired by other paths')
    assert.equals((segment.read_fd(on)), 'on\n', 'the call on on reads on')
    assert.truthy(h.fired, 'fired by the call on on')
    assert.equals(read_bytes(file), 'file new\n', 'file is rewritten')
  end)
  h.restore()
  h.restore()
  for _, p in ipairs({ on, file, other }) do os.remove(p) end
  if not ok then error(err, 0) end
  assert.equals(segment.read_fd, original, 'restore() puts the original back')
end)

assert.run_test('rewrite_before shrinks a file', function()
  local segment = require('quickfix-review.store.segment')
  local path = scratch('a much longer original content\n')
  local h = test_helper.rewrite_before(segment, 'read_fd', path, path, 'short\n')
  local ok, data = pcall(segment.read_fd, path)
  h.restore()
  os.remove(path)
  if not ok then error(data, 0) end
  assert.equals(data, 'short\n', 'exactly the new bytes, nothing of the old tail')
end)

assert.run_test('rewrite_before on a missing file raises and creates nothing', function()
  local segment = require('quickfix-review.store.segment')
  local on = scratch('on\n')
  local file = vim.fn.tempname()
  local h = test_helper.rewrite_before(segment, 'read_fd', on, file, 'bytes\n')
  local ok, err = pcall(segment.read_fd, on)
  h.restore()
  os.remove(on)
  assert.falsy(ok, 'the call raises')
  assert.truthy(tostring(err):find('rewrite_before: could not rewrite ' .. file, 1, true),
    'names the file: ' .. tostring(err))
  assert.falsy(uv.fs_stat(file), 'file still does not exist')
end)

-- Count the calls of mod[name] whose first argument is `on`; returns a
-- counter table ({ n }) and a restore function
local function count_calls(mod, name, on)
  local original = mod[name]
  local counter = { n = 0 }
  mod[name] = function(p, ...)
    if p == on then counter.n = counter.n + 1 end
    return original(p, ...)
  end
  return counter, function() mod[name] = original end
end

-- Rewrite `path` in place (same inode) with `bytes`
local function rewrite_in_place(path, bytes)
  local fd = uv.fs_open(path, 'r+', 438)
  assert.truthy(fd, 'opened ' .. path)
  assert.truthy(uv.fs_ftruncate(fd, 0), 'truncated')
  assert.equals(uv.fs_write(fd, bytes, 0), #bytes, 'written')
  uv.fs_close(fd)
end

assert.run_test('an observer reuses a hash only while the segment is the same file', function()
  reset()
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  qf, store = restart({ segment_max_bytes = 1 }, true)
  assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = 'two' }), 'added, sealing')
  assert.truthy(#segs() >= 2, 'segment 1 sealed')
  local file = require('quickfix-review.file')
  local segment = require('quickfix-review.store.segment')
  local path = test_helper.segment_path(1)
  local counter, restore = count_calls(file, 'read', path)
  local ok, err = pcall(function()
    local observe = segment.observer(events)
    local a = observe(1)
    local b = observe(1)
    assert.equals(counter.n, 1, 'read once for two observes')
    assert.equals(b.sha, a.sha, 'the same sha')
    assert.equals(a.sha, vim.fn.sha256(read_bytes(path)), 'of the segment')
    assert.equals(a.id, file.stat_id(path), 'its id is the file\'s')
    local before = read_bytes(path)
    local swapped = before:gsub('"body":"one"', '"body":"uno"')
    assert.truthy(swapped ~= before and #swapped == #before, 'the same size, other bytes')
    local ino = uv.fs_stat(path).ino
    rewrite_in_place(path, swapped)
    assert.equals(uv.fs_stat(path).ino, ino, 'the same inode')
    assert.truthy(file.stat_id(path) ~= a.id, 'precondition: the stat identity changed')
    local c = observe(1)
    assert.equals(counter.n, 2, 'read again once rewritten')
    assert.equals(c.sha, vim.fn.sha256(swapped), 'the new sha')
    assert.equals(c.id, file.stat_id(path), 'under the new id')
  end)
  restore()
  if not ok then error(err, 0) end
end)

-- A one-segment journal with a checkpoint at its end: the checkpoint's path
-- and its JSON
local function one_checkpoint()
  reset()
  local store = require('quickfix-review.store')
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added one')
  assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = 'two' }), 'added two')
  qf, store = restart() -- a checkpoint at the end of segment 1
  local cp = test_helper.checkpoint_path()
  assert.truthy(cp, 'a checkpoint')
  return cp, read_bytes(cp)
end

assert.run_test('checkpoint.decode refuses what load refuses, for the same reason', function()
  local cp, raw = one_checkpoint()
  local checkpoint = require('quickfix-review.store.checkpoint')
  local j = journal_ref()
  local doc = checkpoint.decode(raw, j)
  assert.truthy(doc, 'the checkpoint decodes')
  assert.truthy(type(doc.prefix_sha) == 'string' and #doc.sealed == 0, 'with its content hashes')
  local function with(fn)
    local d = vim.json.decode(raw)
    fn(d)
    return vim.json.encode(d)
  end
  local cases = {
    { 'does not parse', raw:sub(1, -10) },
    { 'not v3', with(function(d) d.v = 2 end) },
    { 'stale state_v', with(function(d) d.state_v = -1 end) },
    { 'another journal', with(function(d) d.journal_id = 'other' end) },
    { 'no position', with(function(d) d.offset = 0 end) },
    { 'no content hash', with(function(d) d.prefix_sha = nil end) },
    { 'no content hash', with(function(d) d.sealed = { { size = 1, sha = 'x' } } end) },
    { 'bad state', with(function(d) d.state.comments = { x = 1 } end) },
  }
  for _, c in ipairs(cases) do
    local got, why = checkpoint.decode(c[2], j)
    assert.falsy(got, c[1] .. ': refused')
    assert.equals(why, c[1], 'decode gives its reason')
    write_bytes(cp, c[2])
    local _, lwhy = checkpoint.load(cp, j)
    assert.equals(lwhy, c[1], 'and so does load')
  end
end)

assert.run_test('checkpoint.verify checks its segment against one read of it, whole', function()
  local _, raw = one_checkpoint()
  local checkpoint = require('quickfix-review.store.checkpoint')
  local file = require('quickfix-review.file')
  local j = journal_ref()
  local seg = test_helper.segment_path(1)
  local doc = checkpoint.decode(raw, j)
  assert.truthy(doc, 'decoded')
  -- A line after the checkpoint
  local fh = io.open(seg, 'ab')
  fh:write(vim.json.encode({ op = 'test_unknown_op', eid = 'after' }) .. '\n')
  fh:close()
  local function verify_counting(d, path)
    local reads, restore_reads = count_calls(file, 'read', path)
    local opens, restore_opens = count_calls(uv, 'fs_open', path)
    local ok, got, why = pcall(checkpoint.verify, d, j)
    restore_opens()
    restore_reads()
    if not ok then error(got, 0) end
    assert.equals(reads.n, 1, 'one file.read of ' .. path)
    assert.equals(opens.n, 1, 'one open of ' .. path)
    return got, why
  end
  local at = verify_counting(doc, seg)
  assert.truthy(at, 'valid with a line after it')
  assert.equals(at.prefix_sha, doc.prefix_sha, 'with its prefix hash')
  assert.equals(at.snap.data, read_bytes(seg), 'and the read it was checked on: the segment whole')
  assert.equals(vim.fn.sha256(at.snap.data:sub(1, doc.offset)), doc.prefix_sha, 'whose prefix the hash is of')

  local function case(why, d, path)
    local got, reason = verify_counting(d, path or seg)
    assert.falsy(got, why .. ': refused')
    assert.equals(reason, why, 'for its reason')
  end
  case('past the end of the journal', vim.tbl_extend('force', doc, { offset = #read_bytes(seg) + 1 }))
  case('past the end of the journal', vim.tbl_extend('force', doc, { seg = 7 }), test_helper.segment_path(7))
  case('mid-line', vim.tbl_extend('force', doc, { offset = doc.offset - 1 }))
  local before = read_bytes(seg)
  local swapped = before:gsub('"body":"one"', '"body":"uno"')
  assert.truthy(swapped ~= before and #swapped == #before, 'the same size, other bytes')
  rewrite_in_place(seg, swapped)
  case('content changed', doc)
end)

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
    .. ev('import', 'e3', { comments = { fixture_record('c', 'gamma') }, source_sha256 = 'sha-c' })
    .. ev('delete', 'e4', { id = 'b' }))
  write_bytes(dir .. '/000002.jsonl', line(log.segment_header('fixture', 2))
    .. ev('update', 'e5', { id = 'a', set = { body = 'ALPHA' } })
    .. ev('add', 'e6', { comment = fixture_record('d', 'delta') }))
  return dir
end

-- What a replay returned, printed: its state's comments, trash and
-- removals, its imports, ids and records
local function replayed(r)
  local function keys(t)
    if t == nil then return nil end
    local out = vim.tbl_keys(t)
    table.sort(out)
    return out
  end
  local records
  if r.records then
    records = {}
    for i, c in ipairs(r.records) do records[i] = c.id .. ':' .. c.body end
  end
  local removed = {}
  for i, x in ipairs(r.state.removed) do removed[i] = x.id .. ':' .. x.op .. ':' .. x.eid end
  return vim.inspect({
    comments = bodies(r.state.comments), trash = keys(r.state.trash), removed = removed,
    imports = keys(r.imports), ids = keys(r.ids), records = records,
  })
end

assert.run_test('migrate\'s and adopt\'s replays of a journal return the same state, ids and records as a fixture', function()
  local journal = require('quickfix-review.store.journal')
  local dir = fixture_journal()
  local ok, err = pcall(function()
    -- As migrate's legacy_review calls it
    local r, rerr = journal.replay(dir, {}, {})
    assert.truthy(r, 'replayed: ' .. tostring(rerr))
    assert.equals(replayed(r), vim.inspect({
      comments = 'ALPHA,gamma,delta', trash = { 'b' }, removed = { 'b:delete:e4' }, imports = { 'sha-c' },
      ids = { 'a', 'b', 'c', 'd' }, records = { 'a:alpha', 'b:beta', 'c:gamma', 'd:delta' },
    }), 'with ids and records')
    -- As adopt and migrate's moved_to_repo call it
    r, rerr = journal.replay(dir)
    assert.truthy(r, 'replayed: ' .. tostring(rerr))
    assert.equals(replayed(r), vim.inspect({
      comments = 'ALPHA,gamma,delta', trash = { 'b' }, removed = { 'b:delete:e4' }, imports = { 'sha-c' },
    }), 'without')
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
  vim.fn.delete(checkpoints, 'rf')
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
  qf, store = restart() -- quitting writes a checkpoint
  assert.truthy(test_helper.checkpoint_path(), 'a checkpoint was written')
  assert.equals(bodies(store.all()), 'ONE', 'still after a restart')
  qf, store = restart({}, true)
  assert.equals(bodies(store.all()), 'ONE', 'and from that checkpoint')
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
  vim.fn.delete(checkpoints, 'rf')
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
  qf, store = restart() -- quitting writes a checkpoint
  assert.equals(bodies(store.all()), 'ONE,' .. LONG, 'still after a restart')
  qf, store = restart({}, true)
  assert.equals(bodies(store.all()), 'ONE,' .. LONG, 'and from that checkpoint')
end)

assert.run_test(':ReviewSave after a rewrite more than 256 bytes back writes no checkpoint and says why', function()
  local store, seg1, swapped = one_far_back()
  rewrite_in_place(seg1, swapped)
  local files = vim.inspect(test_helper.checkpoint_files())
  local ok, msg
  capture_notify(function() ok, msg = store.save() end)
  assert.falsy(ok, ':ReviewSave fails')
  assert.truthy(tostring(msg):find('Could not write a checkpoint in', 1, true), 'reported: ' .. tostring(msg))
  assert.truthy(tostring(msg):find('no checkpoint written:', 1, true), 'no checkpoint: ' .. tostring(msg))
  assert.truthy(tostring(msg):find('was rewritten', 1, true), 'and why: ' .. tostring(msg))
  assert.equals(vim.inspect(test_helper.checkpoint_files()), files, 'no new checkpoint file')
  assert.equals(bodies(store.all()), 'one,' .. LONG, 'the old comments are still listed')
  qf, store = restart() -- a quit tries again
  assert.equals(vim.inspect(test_helper.checkpoint_files()), files, 'the quit wrote none either')
  assert.equals(bodies(store.all()), 'ONE,' .. LONG, 'a restart shows the rewritten comments')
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

assert.run_test('a stale try leaves no ids: a replay with ids and records holds each comment once', function()
  local journal = require('quickfix-review.store.journal')
  local reader = require('quickfix-review.store.reader')
  local dir = fixture_journal()
  local sets = {}
  local ids = setmetatable({}, { __newindex = function(t, k, v)
    sets[k] = (sets[k] or 0) + 1
    rawset(t, k, v)
  end })
  local original = reader.read
  local reads = 0
  reader.read = function(...)
    reads = reads + 1
    if reads == 1 then return 'stale' end
    return original(...)
  end
  local ok, err = pcall(function()
    local r, rerr = journal.replay(dir, ids, {})
    assert.truthy(r, 'replayed: ' .. tostring(rerr))
    assert.equals(reads, 2, 'a stale try, then one that read')
    assert.equals(replayed(r), vim.inspect({
      comments = 'ALPHA,gamma,delta', trash = { 'b' }, removed = { 'b:delete:e4' }, imports = { 'sha-c' },
      ids = { 'a', 'b', 'c', 'd' }, records = { 'a:alpha', 'b:beta', 'c:gamma', 'd:delta' },
    }), 'each record once')
    assert.equals(vim.inspect(sets), vim.inspect({ a = 1, b = 1, c = 1, d = 1 }), 'each id set once')
  end)
  reader.read = original
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

-- Properties of a sync over generated histories (test/gen_journal.lua): the
-- steps another Neovim and git take on the journal, with this instance
-- syncing between them where the seed says

local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local COMMENT_KEYS = { 'id', 'filename', 'kind', 'body', 'response', 'lnum', 'end_lnum' }

-- `list` (comment records) as the fields the generator writes, printed
local function shape(list)
  local out = {}
  for i, c in ipairs(list) do
    local o = {}
    for _, k in ipairs(COMMENT_KEYS) do o[k] = c[k] end
    out[i] = o
  end
  return vim.inspect(out)
end

-- The comments in memory, as shape prints them
local function in_memory() return shape(require('quickfix-review.store.journal').comments()) end

-- A fresh instance with no review on disk, for a history to write
local function fresh_review()
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  qf = restart(nil, true)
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
  local _, store2 = restart({ segment_max_bytes = 1 }, true)
  assert.truthy(store2.add({ filename = abs, lnum = 2, kind = 'note', body = 'two' }), 'added two')
  assert.length(segs(), 2, 'two segments')
  test_helper.plant_checkpoints(checkpoints, events)
  _, store2 = restart({}, true)
  assert.truthy(store2.add({ filename = abs, lnum = 3, kind = 'note', body = 'three' }), 'added three')
  _, store2 = restart({}, true)
  local with = vim.inspect(store2.all())
  assert.length(store2.all(), 3, 'three comments with the leftover files')
  vim.fn.delete(checkpoints, 'rf')
  _, store2 = restart({}, true)
  assert.equals(vim.inspect(store2.all()), with, 'the same comments with the dir deleted')
end)

test_helper.remove_storage()
qf = restart({}, true)
test_helper.cleanup_test_environment()

return assert
