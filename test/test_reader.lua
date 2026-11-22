-- Tests for the journal's reader (lua/quickfix-review/store/reader.lua): a
-- cursor over the segments that checks each file against what it read of it
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning journal reader tests...')

local qf = test_helper.setup_test_environment()
local test_file = test_helper.create_test_file([[
line 1
line 2
line 3
]])
local abs = vim.fn.fnamemodify(test_file, ':p')
local storage_file = test_helper.storage_file
local events = test_helper.events_path()
local uv = vim.uv or vim.loop

-- Simulate quitting (with no checkpoint) and reopening Neovim
local function restart()
  for name, _ in pairs(package.loaded) do
    if name:match('^quickfix%-review') then package.loaded[name] = nil end
  end
  qf = require('quickfix-review')
  qf.setup({ storage_file = storage_file })
  return require('quickfix-review.store')
end

-- A fresh instance with no review on disk
local function fresh_review()
  vim.fn.setqflist({}, 'f')
  test_helper.remove_storage()
  return restart()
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

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local data = fh:read('*a')
  fh:close()
  return data
end

local function write_bytes(path, bytes)
  local fh = io.open(path, 'wb')
  assert.truthy(fh, 'opened ' .. path)
  fh:write(bytes)
  fh:close()
end

-- Rename a file holding `bytes` over `path` (a git checkout)
local function replace(path, bytes)
  local tmp = path .. '.tmp.test'
  write_bytes(tmp, bytes)
  assert.truthy(uv.fs_rename(tmp, path), 'renamed over ' .. path)
end

-- An add event's line, as another Neovim writes it
local function add_line(id, body)
  return vim.json.encode({ op = 'add', eid = 'e-' .. id, ts = 1700000000000,
    comment = { id = id, filename = 'a.lua', kind = 'note', body = body or id, lnum = 1, end_lnum = 1 } }) .. '\n'
end

local function ids_of(list)
  local out = {}
  for i, c in ipairs(list) do out[i] = c.id end
  return table.concat(out, ',')
end

local function sync_data(opts) return require('quickfix-review.store.sync').sync_data(opts) end

-- Run fn with mod[name] replaced by wrap(original, ...)
local function wrapping(mod, name, wrap, fn)
  local original = mod[name]
  mod[name] = function(...) return wrap(original, ...) end
  local ok, a, b = pcall(fn)
  mod[name] = original
  if not ok then error(a, 0) end
  return a, b
end

-- A sink that collects the bodies of the comments it is handed in `into`
local function bodies_into(into)
  return function(evs)
    for _, ev in ipairs(evs) do
      if ev.comment then table.insert(into, ev.comment.body) end
    end
  end
end

assert.run_test('reader.new at segment 1: stale when it is missing or of another journal', function()
  local reader = require('quickfix-review.store.reader')
  local log = require('quickfix-review.log')
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local ok, err = pcall(function()
    local sunk = {}
    assert.equals(reader.new(dir, 'j', bodies_into(sunk)), 'stale', 'segment 1 missing: stale')
    local seg1 = dir .. '/000001.jsonl'
    write_bytes(seg1, vim.json.encode(log.segment_header('other', 1)) .. '\n' .. add_line('a'))
    assert.equals(reader.new(dir, 'j', bodies_into(sunk)), 'stale', 'of another journal: stale')
    assert.length(sunk, 0, 'nothing sunk')
    write_bytes(seg1, vim.json.encode(log.segment_header('j', 1)) .. '\n' .. add_line('a') .. '{"torn')
    local R = reader.new(dir, 'j', bodies_into(sunk))
    assert.truthy(type(R) == 'table', 'of this journal: a reader')
    assert.equals(table.concat(sunk, ','), 'a', 'its comments sunk')
    local bytes = read_bytes(seg1)
    assert.equals(R.seg, 1, 'in segment 1')
    assert.equals(R.offset, #bytes - #'{"torn', 'after its last complete line')
    assert.equals(R.lines, 2, 'two lines before it')
    assert.equals(R.tail, bytes:sub(1, R.offset), 'its tail')
    assert.equals(R.ino, uv.fs_stat(seg1).ino, 'its inode')
  end)
  vim.fn.delete(dir, 'rf')
  if not ok then error(err, 0) end
end)

assert.run_test('a load the journal keeps changing under fails with kept changing while it was read, the review unchanged',
  function()
  local store = fresh_review()
  assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'one' }), 'added')
  local journal = require('quickfix-review.store.journal')
  local reader = require('quickfix-review.store.reader')
  local before, comments = journal.position(), ids_of(journal.comments())
  assert.equals(before.mode, 'v3', 'loaded')
  local seg1 = test_helper.segment_path(1)
  -- Replaced: the next sync loads the review again
  replace(seg1, read_bytes(seg1) .. add_line('other'))
  local calls_of_read = 0
  local ok, err
  local calls = capture_notify(function()
    ok, err = wrapping(reader, 'read', function()
      calls_of_read = calls_of_read + 1
      return 'stale'
    end, function() return sync_data({ full = true }) end)
  end)
  assert.falsy(ok, 'the sync fails')
  assert.equals(err, events .. ' kept changing while it was read', 'says why')
  assert.equals(calls_of_read, 3, 'after 3 tries')
  local shown = 0
  for _, c in ipairs(calls) do
    if tostring(c.msg):find(events .. ' kept changing while it was read; the review will not be modified', 1, true) then
      shown = shown + 1
    end
  end
  assert.equals(shown, 1, 'the refusal is shown once: ' .. vim.inspect(calls))
  assert.equals(vim.inspect(journal.position()), vim.inspect(before), 'the position is unchanged')
  assert.equals(ids_of(journal.comments()), comments, 'the comments in memory are unchanged')
  -- Nothing failing, the next sync loads it
  assert.truthy(sync_data(), 'the next sync reads')
  assert.equals(ids_of(journal.comments()), comments .. ',other', 'and loads the review again')
end)

-- Properties over generated histories (test/gen_journal.lua)

local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local NEOVIM_ONLY = { kinds = gen.KINDS.neovim }

-- One sync of this instance, with no Lua error: ok, err, and how many times
-- it loaded the review again (migrate.open: only when what it read is stale)
local function sync_once()
  local migrate = require('quickfix-review.store.migrate')
  local original = migrate.open
  local reloads = 0
  migrate.open = function(...)
    reloads = reloads + 1
    return original(...)
  end
  local ok, res, err
  capture_notify(function() ok, res, err = pcall(sync_data) end)
  migrate.open = original
  if not ok then error('a sync raised: ' .. tostring(res), 0) end
  return res, err, reloads
end

-- A sink that appends the events it is handed to `into`
local function collect(into)
  return function(evs)
    for _, ev in ipairs(evs) do table.insert(into, ev) end
  end
end

-- The fields of reader R that say where it is, printed
local function where(R)
  return vim.inspect({ seg = R.seg, path = R.path, ino = R.ino, offset = R.offset, lines = R.lines, tail = R.tail,
    sealed = R.sealed })
end

-- Run fn with file.read replaced by wrap(original, ...)
local function wrapping_read(wrap, fn)
  local file = require('quickfix-review.file')
  local original = file.read
  file.read = function(...) return wrap(original, ...) end
  local ok, a, b = pcall(fn)
  file.read = original
  if not ok then error(a, 0) end
  return a, b
end

-- Run the steps of `seed`'s history (opts) on the review's events dir,
-- calling at_sync(rng) where the seed says, then syncing
local function run_history(seed, opts, at_sync)
  local rng = gen.rng(seed * 31 + 3)
  fresh_review()
  for _, step in ipairs(gen.history(seed, opts)) do
    step.run(events)
    if rng:int(1, 2) == 1 then
      capture_notify(function() at_sync(rng) end)
    end
  end
  capture_notify(function() at_sync(rng) end)
end

assert.run_test('property: same as today: without git steps, reader.read sinks what a sync applies and ends there', function()
  local compared = 0
  gen.check('same as today', function(seed)
    run_history(seed, NEOVIM_ONLY, function()
      local journal = require('quickfix-review.store.journal')
      local reader = require('quickfix-review.store.reader')
      local R = journal._reader()
      local sunk, ret = {}, nil
      if R then ret = reader.read(R, collect(sunk)) end
      -- The sync, the events it applies recorded
      local reduce = require('quickfix-review.reduce')
      local original = reduce.apply
      local applied = {}
      reduce.apply = function(state, ev)
        table.insert(applied, ev)
        return original(state, ev)
      end
      local ok, sres, serr, reloads = pcall(sync_once)
      reduce.apply = original
      if not ok then error(sres, 0) end
      if not R then return end
      if not sres then error('the sync failed: ' .. tostring(serr), 0) end
      if reloads > 0 then error('a sync reloaded; reader.read returned ' .. tostring(ret), 0) end
      if ret ~= true then error('reader.read returned ' .. tostring(ret) .. ', the sync read on', 0) end
      if vim.inspect(sunk) ~= vim.inspect(applied) then
        error('reader.read sank ' .. vim.inspect(sunk) .. '\nthe sync applied ' .. vim.inspect(applied), 0)
      end
      if where(R) ~= where(journal._reader()) then
        error('reader.read ended at ' .. where(R) .. '\nthe sync at ' .. where(journal._reader()), 0)
      end
      compared = compared + 1
    end)
  end, NEOVIM_ONLY)
  assert.truthy(compared > 0, 'some sync was compared')
end)

-- The ways a file.read call is made to fail: its error and code
local FAILURES = {
  { 'ENOENT: no such file or directory', 'ENOENT' },
  { 'EIO: i/o error', 'EIO' },
  { 'short read', nil },
}

assert.run_test('property: whole or nothing: a failed read leaves the reader where its last step moved it', function()
  local failed = 0
  gen.check('whole or nothing', function(seed)
    run_history(seed, NEOVIM_ONLY, function(rng)
      local journal = require('quickfix-review.store.journal')
      local reader = require('quickfix-review.store.reader')
      local R0 = journal._reader()
      if R0 then
        -- A clean read, its file.read calls counted
        local clean, all = vim.deepcopy(R0), {}
        local calls = 0
        local cret = wrapping_read(function(original, ...)
          calls = calls + 1
          return original(...)
        end, function() return reader.read(clean, collect(all)) end)
        -- The same read with call c failing
        local c, how = rng:int(1, calls), FAILURES[rng:int(1, #FAILURES)]
        local B, sunk = vim.deepcopy(R0), {}
        local last = vim.inspect(B)
        local sink = collect(sunk)
        local n = 0
        local bret = wrapping_read(function(original, path, ...)
          n = n + 1
          if n == c then return nil, 'Could not read ' .. path .. ': ' .. how[1], how[2] end
          return original(path, ...)
        end, function()
          return reader.read(B, function(...)
            sink(...)
            last = vim.inspect(B)
          end)
        end)
        local said = string.format('call %d of %d failing with %s (returned %s)', c, calls, how[1], tostring(bret))
        if vim.inspect(B) ~= last then
          error(said .. ': the reader is not where its last step left it:\n' .. vim.inspect(B) .. '\nnot\n' .. last, 0)
        end
        -- Reading on from there gives the rest: nothing lost or read twice
        local rret = reader.read(B, collect(sunk))
        if rret ~= cret then error(said .. ': reading on returned ' .. tostring(rret), 0) end
        if vim.inspect(sunk) ~= vim.inspect(all) then
          error(said .. ': sank ' .. vim.inspect(sunk) .. '\nnot ' .. vim.inspect(all), 0)
        end
        if where(B) ~= where(clean) then error(said .. ': ended at ' .. where(B) .. '\nnot ' .. where(clean), 0) end
        failed = failed + 1
      end
      sync_once()
    end)
  end, NEOVIM_ONLY)
  assert.truthy(failed > 0, 'some read was made to fail')
end)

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

local function in_memory() return shape(require('quickfix-review.store.journal').comments()) end

-- Wrap file.read (of this instance's modules) to record what it returns
-- and to run a hook before its call number `at`. Returns the recorder:
-- { bytes(path, ino) (what was read of that file: each read to the end
-- overlaid at its offset in order, a read of a prefix only extending it),
-- latest[path] (the inode of the last read to the end), arm(at, fn),
-- fire() (runs an armed hook not yet run), stop() }
local function recorder()
  local file = require('quickfix-review.file')
  local original = file.read
  local bufs, latest = {}, {}
  local armed = nil
  local r = { latest = latest }
  file.read = function(path, from, upto, ...)
    if armed then
      armed.n = armed.n + 1
      if armed.n == armed.at then r.fire() end
    end
    local snap, err, code = original(path, from, upto, ...)
    if snap then
      local key = path .. ':' .. snap.stat.ino
      local buf = bufs[key] or ''
      local at = snap.from
      if #buf < at then buf = buf .. string.rep('\0', at - #buf) end
      if upto == nil then
        buf = buf:sub(1, at) .. snap.data
        latest[path] = snap.stat.ino
      elseif #buf < at + #snap.data then
        buf = buf .. snap.data:sub(#buf - at + 1)
      end
      bufs[key] = buf
    end
    return snap, err, code
  end
  function r.bytes(path, ino) return bufs[path .. ':' .. tostring(ino)] end
  function r.arm(at, fn) armed = { at = at, n = 0, fn = fn } end
  function r.fire()
    local a = armed
    armed = nil
    if a then a.fn() end
  end
  function r.stop() file.read = original end
  return r
end

-- The comments of the bytes `rec` recorded for the reader's segments: each
-- before R.seg as last read to its end, R.seg (inode R.ino) up to R.offset;
-- replayed by the oracle in a scratch dir. nil and why, when a segment's
-- bytes were not all read.
local function replay_of_read(rec, R)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  for n = 1, R.seg do
    local path = test_helper.segment_path(n)
    local ino = n == R.seg and R.ino or rec.latest[path]
    local data = rec.bytes(path, ino)
    if not data then return nil, 'segment ' .. n .. ' (inode ' .. tostring(ino) .. ') was never read' end
    if n == R.seg then data = data:sub(1, R.offset) end
    if data:find('\0', 1, true) then return nil, 'segment ' .. n .. ' was not read whole' end
    write_bytes(dir .. '/' .. string.format('%06d.jsonl', n), data)
  end
  local got = shape(gen.oracle(dir))
  vim.fn.delete(dir, 'rf')
  return got
end

-- Whether at most two syncs bring the comments in memory to the oracle's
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

assert.run_test('property: races: git acting between two reads of a sync, a sync that does not reload holds what it read',
  function()
  local compared, injected, skipped, steps = 0, 0, 0, 0
  gen.check('races', function(seed)
    local rng = gen.rng(seed * 31 + 7)
    fresh_review()
    local rec = recorder()
    local ok, err = pcall(function()
      local function check(what)
        local res, serr, reloads = sync_once()
        rec.fire()
        if not res or reloads > 0 then return end
        local R = require('quickfix-review.store.journal')._reader()
        if not R then return end
        local want, why = replay_of_read(rec, R)
        if not want then error(what .. ': ' .. why .. ' (' .. tostring(serr) .. ')', 0) end
        local got = in_memory()
        if got ~= want then
          error(what .. ': in memory ' .. got .. '\nthe bytes read at ' .. where(R) .. ' hold ' .. want, 0)
        end
        compared = compared + 1
      end
      for i, step in ipairs(gen.history(seed)) do
        steps = steps + 1
        -- A step that would change a segment after its next one exists (git
        -- rewriting it, or creating the next while a write is in flight) is
        -- left out: a sealed segment changed later is not this bean's
        -- (quickfix-review-nvim-wuij)
        local n = step.kind ~= 'seal' and tonumber(step.describe:match('(%d+)%.jsonl'))
        if n and uv.fs_stat(test_helper.segment_path(n + 1)) then
          skipped = skipped + 1
        elseif step.by == 'git' and rng:int(1, 2) == 1 then
          -- Before one of the next sync's file.read calls (or after it)
          rec.arm(rng:int(1, 6), function() step.run(events) end)
          injected = injected + 1
          check('the sync step ' .. i .. ' ran inside')
        else
          step.run(events)
          if rng:int(1, 2) == 1 then check('the sync after step ' .. i) end
        end
      end
      check('the last sync')
      local settled, got, want = settles()
      if not settled then error('it did not settle: in memory ' .. got .. '\nthe oracle ' .. want, 0) end
    end)
    rec.stop()
    if not ok then error(err, 0) end
  end)
  assert.truthy(compared > 0 and injected > 0, 'some sync was compared, and git ran inside some')
  assert.truthy(skipped < steps / 4, 'most steps were taken (' .. skipped .. ' of ' .. steps .. ' left out)')
end)

assert.run_test('property: no append behind a segment: a comment command appends only while no next segment exists',
  function()
  local appends = 0
  gen.check('no append behind', function(seed)
    local rng = gen.rng(seed * 31 + 11)
    fresh_review()
    local log = require('quickfix-review.log')
    local segment = require('quickfix-review.store.segment')
    local original = log.append
    local behind = nil
    log.append = function(path, ...)
      local n = tonumber(path:match('(%d+)%.jsonl$'))
      if n and uv.fs_stat(segment.path(events, n + 1)) then behind = behind or path end
      appends = appends + 1
      return original(path, ...)
    end
    local ok, err = pcall(function()
      for i, step in ipairs(gen.history(seed)) do
        step.run(events)
        if rng:int(1, 3) == 1 then
          capture_notify(function()
            require('quickfix-review.store').add({ filename = abs, lnum = 1, kind = 'note', body = 'after ' .. i })
          end)
          if behind then error('the add after step ' .. i .. ' appended to ' .. behind .. ', which has a next', 0) end
        end
      end
    end)
    log.append = original
    if not ok then error(err, 0) end
  end)
  assert.truthy(appends > 0, 'some comment was appended')
end)

assert.run_test('the next segment missing reads the rest; one that cannot be read is an error before any move', function()
  fresh_review()
  local store = require('quickfix-review.store')
  capture_notify(function()
    assert.truthy(store.add({ filename = abs, lnum = 1, kind = 'note', body = 'first' }), 'a comment')
  end)
  local journal = require('quickfix-review.store.journal')
  local reader = require('quickfix-review.store.reader')
  local R0 = vim.deepcopy(journal._reader())
  capture_notify(function()
    assert.truthy(store.add({ filename = abs, lnum = 2, kind = 'note', body = 'second' }), 'another')
  end)
  local seg2 = test_helper.segment_path(2)
  assert.falsy(uv.fs_stat(seg2), 'no segment 2')

  -- Missing: the rest of segment 1 is read
  local R, sunk = vim.deepcopy(R0), {}
  local ret, err = reader.read(R, collect(sunk))
  assert.equals(ret, true, 'it reads: ' .. tostring(err))
  assert.length(sunk, 1, 'the new event')
  assert.equals(R.seg, 1, 'still on segment 1')
  assert.truthy(R.offset > R0.offset, 'past where it was')

  -- Opening it fails with EIO: the error, nothing moved
  local B = vim.deepcopy(R0)
  local before = vim.inspect(B)
  local bsunk = {}
  ret, err = wrapping_read(function(original, path, ...)
    if path == seg2 then return nil, 'Could not read ' .. path .. ': EIO: i/o error', 'EIO' end
    return original(path, ...)
  end, function() return reader.read(B, collect(bsunk)) end)
  assert.equals(ret, nil, 'no result')
  assert.equals(err, 'Could not read ' .. seg2 .. ': EIO: i/o error', 'the error')
  assert.length(bsunk, 0, 'nothing sunk')
  assert.equals(vim.inspect(B), before, 'the reader unchanged')
end)

assert.run_test('a reader bound to an fs reads through it, a move-on included', function()
  local reader = require('quickfix-review.store.reader')
  local file = require('quickfix-review.file')
  local log = require('quickfix-review.log')
  local segment = require('quickfix-review.store.segment')
  -- A generated history of at least two segments
  local seed = 0
  repeat
    seed = seed + 1
    assert.truthy(seed <= gen.SEEDS, 'some history has two segments')
    fresh_review()
    for _, step in ipairs(gen.history(seed, NEOVIM_ONLY)) do step.run(events) end
  until uv.fs_stat(segment.path(events, 2))
  local virtual = events .. '.virtual'
  assert.falsy(uv.fs_stat(virtual), 'the virtual dir does not exist')
  local function remap(p) return p:sub(1, #virtual) == virtual and events .. p:sub(#virtual + 1) or p end
  local fs = setmetatable({
    stat = function(p) return file.disk.stat(remap(p)) end,
    open = function(p, ...) return file.disk.open(remap(p), ...) end,
  }, { __index = file.disk })
  local jid = log.header_of(read_bytes(segment.path(events, 1))).journal_id

  local want, got = {}, {}
  local D = reader.new(events, jid, collect(want))
  local V = reader.new(virtual, jid, collect(got), nil, fs)
  assert.truthy(type(D) == 'table' and type(V) == 'table', 'both start: ' .. tostring(D) .. ', ' .. tostring(V))
  assert.equals(reader.read(D, collect(want)), true, 'the default reader reads')
  assert.equals(reader.read(V, collect(got)), true, 'the bound reader reads')
  assert.truthy(D.seg >= 2, 'it moved on')
  assert.equals(vim.inspect(got), vim.inspect(want), 'the same events')
  assert.equals(remap(V.path), D.path, 'the same segment')
  local function pos(R) return vim.inspect({ R.seg, R.ino, R.offset, R.lines, R.tail, R.sealed }) end
  assert.equals(pos(V), pos(D), 'the same position and sealed identities')

  -- Skipping the fs finds nothing
  assert.equals(reader.new(virtual, jid, collect({})), 'stale', 'a reader on the virtual dir without the fs')
  local S, sunk = reader.new(virtual, jid, collect({}), nil, fs), {}
  S.fs = nil
  local ret = reader.read(S, collect(sunk))
  assert.equals(ret, 'stale', 'a read past segment 1 without the fs')
  assert.length(sunk, 0, 'nothing sunk')
end)

assert.run_test('Reproduction: the next segment away between two of a sync\'s reads: no error, and it is read', function()
  fresh_review()
  capture_notify(function()
    assert.truthy(require('quickfix-review.store').add({ filename = abs, lnum = 1, kind = 'note', body = 'first' }),
      'a comment')
  end)
  local journal = require('quickfix-review.store.journal')
  local log = require('quickfix-review.log')
  local jid = journal.position().journal_id
  local seg2 = test_helper.segment_path(2)
  write_bytes(seg2, vim.json.encode(log.segment_header(jid, 2)) .. '\n' .. add_line('second'))
  local aside = seg2 .. '.aside'
  local file = require('quickfix-review.file')
  local original = file.read
  local away, moved = false, false
  file.read = function(path, ...)
    -- Back before the next read
    if away then
      assert.truthy(uv.fs_rename(aside, seg2), 'renamed back')
      away = false
    end
    local snap, err, code = original(path, ...)
    -- Aside after the first read of it
    if path == seg2 and snap and not moved then
      assert.truthy(uv.fs_rename(seg2, aside), 'renamed aside')
      away, moved = true, true
    end
    return snap, err, code
  end
  local res, err
  local notified = capture_notify(function() res, err = sync_data() end)
  file.read = original
  assert.truthy(moved and uv.fs_stat(seg2), "it was moved aside, and is back")
  assert.truthy(res, 'the sync succeeds: ' .. tostring(err))
  assert.length(notified, 0, 'nothing is reported: ' .. vim.inspect(notified))
  assert.truthy(ids_of(journal.comments()):find('second', 1, true), 'the new comment is listed')
  assert.equals(journal.position().seg, 2, 'the position names segment 2')
end)

test_helper.remove_storage()
restart()
test_helper.cleanup_test_environment()

return assert
