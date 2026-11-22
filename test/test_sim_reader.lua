-- A seeded simulation of the journal's reader racing git: an in-memory fs
-- under a scheduler of coroutines, so a seed decides when a segment is
-- replaced, down to between the reader opening a file and reading it
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')

print('\nRunning simulated reader race tests...')

test_helper.setup_test_environment()

local file = require('quickfix-review.file')
local log = require('quickfix-review.log')
local reader = require('quickfix-review.store.reader')
local segment = require('quickfix-review.store.segment')

-- Every kind but the in-place rewrites: a byte rewritten under an open
-- handle is a change in progress, which the simulator does not model
local KINDS = vim.list_extend(vim.list_extend({}, gen.KINDS.neovim),
  vim.tbl_filter(function(k) return k ~= 'rewrite_tail' end, gen.KINDS.git))
local RENAMES = { replace_current = true, replace_next = true }

local function shape(list) return vim.inspect(list) end

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local data = fh:read('*a')
  fh:close()
  return data
end

local function write_bytes(path, bytes)
  local fh = io.open(path, 'wb')
  if not fh then error('could not open ' .. path, 0) end
  fh:write(bytes)
  fh:close()
end

-- The comments `header` (a header line) followed by `events` as lines hold
local function fold(header, events)
  local dir = vim.fn.tempname() .. '-fold'
  vim.fn.mkdir(dir, 'p')
  local lines = { header }
  for _, ev in ipairs(events) do table.insert(lines, vim.json.encode(ev) .. '\n') end
  write_bytes(dir .. '/000001.jsonl', table.concat(lines))
  local got = shape(gen.oracle(dir))
  vim.fn.delete(dir, 'rf')
  return got
end

---------------------------------------------------------------------------
-- The simulated fs. State: files by inode ({ ino, data, mtime }), the inode
-- each path is bound to, and the open handles (fd -> { ino, path }).
-- Property: every snapshot one file.read returns, stat and bytes, is of one
-- file; after a replacement the next open of the path gets the new file.
-- Open handles: a replacement is one step that binds the path to a new,
-- complete file with an inode never used before; a handle keeps reporting
-- the bytes and stat of the file it opened (fstat and read go through the
-- handle's inode, never the path). Replaced files are kept, never written.
local function new_sim(rng)
  local S = { files = {}, paths = {}, handles = {}, trace = {}, clock = 0, next_ino = 1, next_fd = 3,
    replaced_open = 0, saw_new = 0, fresh = {} }

  local function tick()
    S.clock = S.clock + 1
    return { sec = 1700000000 + S.clock, nsec = S.clock % 1000 }
  end
  local function stat_of(f)
    return { dev = 1, ino = f.ino, size = #f.data, mtime = f.mtime, ctime = f.mtime, type = 'file' }
  end
  local function name(path) return vim.fs.basename(path) end
  local function note(who, what) table.insert(S.trace, who .. ' ' .. what) end

  -- Bind `path` to a new file holding `data`
  function S.bind(path, data)
    local f = { ino = S.next_ino, data = data, mtime = tick() }
    S.next_ino = S.next_ino + 1
    S.files[f.ino] = f
    S.paths[path] = f.ino
    return f
  end

  -- Yield to the scheduler before an fs call, when run by an actor (LuaJIT:
  -- coroutine.running() is nil on the main thread)
  local function turn()
    if coroutine.running() then coroutine.yield() end
  end

  -- The fs calls, dispatched here: every call answers from the simulated
  -- files, fstat and read from the handle's own inode (Open handles)
  S.fs = {
    stat = function(path)
      turn()
      local ino = S.paths[path]
      note('plugin', 'stat ' .. name(path) .. ' -> ' .. (ino and ('ino ' .. ino) or 'ENOENT'))
      if not ino then return nil, 'ENOENT: no such file: ' .. path, 'ENOENT' end
      return stat_of(S.files[ino])
    end,
    open = function(path)
      turn()
      local ino = S.paths[path]
      if not ino then
        note('plugin', 'open ' .. name(path) .. ' -> ENOENT')
        return nil, 'ENOENT: no such file: ' .. path, 'ENOENT'
      end
      local fd = S.next_fd
      S.next_fd = fd + 1
      S.handles[fd] = { ino = ino, path = path }
      if S.fresh[path] and S.fresh[path] == ino then
        S.saw_new = S.saw_new + 1
        S.fresh[path] = nil
      end
      note('plugin', string.format('open %s -> fd %d (ino %d)', name(path), fd, ino))
      return fd
    end,
    fstat = function(fd)
      turn()
      local h = S.handles[fd]
      local st = stat_of(S.files[h.ino])
      note('plugin', string.format('fstat fd %d (%s) -> ino %d size %d', fd, name(h.path), st.ino, st.size))
      return st
    end,
    read = function(fd, size, offset)
      turn()
      local h = S.handles[fd]
      local data = S.files[h.ino].data:sub(offset + 1, offset + size)
      note('plugin', string.format('read fd %d (%s, ino %d) [%d, +%d) -> %d bytes', fd, name(h.path), h.ino, offset,
        size, #data))
      return data
    end,
    close = function(fd)
      turn()
      local h = S.handles[fd]
      S.handles[fd] = nil
      note('plugin', string.format('close fd %d (%s)', fd, name(h.path)))
      return true
    end,
  }

  -- Mirror the segments of the real dir `dir` (just changed by `step`) into
  -- the simulation as one step: the renamed segment replaced, a new one
  -- created, a missing one removed, any other change an append in place
  function S.mirror(dir, step)
    local target = RENAMES[step.kind] and tonumber(step.describe:match('(%d+)%.jsonl'))
    local names = {}
    for n in vim.fs.dir(dir) do
      if n:match('^%d+%.jsonl$') then names[dir .. '/' .. n] = true end
    end
    for path in pairs(S.paths) do names[path] = true end
    local sorted = vim.tbl_keys(names)
    table.sort(sorted)
    for _, path in ipairs(sorted) do
      local data = read_bytes(path)
      local ino = S.paths[path]
      if not data then
        S.paths[path] = nil
        note('editor', 'remove ' .. name(path))
      elseif not ino then
        local f = S.bind(path, data)
        note('editor', string.format('create %s -> ino %d', name(path), f.ino))
      elseif target and path == segment.path(dir, target) then
        for _, h in pairs(S.handles) do
          if h.ino == ino then
            S.replaced_open = S.replaced_open + 1
            break
          end
        end
        local f = S.bind(path, data)
        S.fresh[path] = f.ino
        note('editor', string.format('replace %s -> ino %d (was %d)', name(path), f.ino, ino))
      elseif data ~= S.files[ino].data then
        local f = S.files[ino]
        if data:sub(1, #f.data) ~= f.data then
          error(step.describe .. ' changed ' .. name(path) .. ' other than by an append', 0)
        end
        note('editor', string.format('append %d bytes to %s (ino %d)', #data - #f.data, name(path), ino))
        f.data, f.mtime = data, tick()
      end
    end
  end

  -- The scheduler: the seed picks the next runnable actor, each resumed to
  -- its next fs call (or step)
  function S.run(actors)
    while true do
      local live = {}
      for _, a in ipairs(actors) do
        if coroutine.status(a.co) ~= 'dead' then table.insert(live, a) end
      end
      if #live == 0 then return end
      local a = live[rng:int(1, #live)]
      local ok, err = coroutine.resume(a.co)
      if not ok then error(a.name .. ": " .. debug.traceback(a.co, tostring(err)), 0) end
    end
  end
  return S
end

---------------------------------------------------------------------------
-- One run of a seed: the editor takes the seed's history (in a real
-- scratch dir mirrored into the simulation), the plugin loads with
-- reader.new then reader.read until the editor is done.
-- Returns { trace, result, replaced_open, saw_new, compared }
local function race(seed)
  local rng = gen.rng(seed * 31 + 5)
  local S = new_sim(rng)
  local dir = vim.fn.tempname() .. '-sim.events'
  local steps = gen.history(seed, { kinds = KINDS })
  local compared = 0

  -- Recorder of file.read: checks each snapshot is one file's, and keeps
  -- the bytes read by path and inode (as test_reader.lua's recorder)
  local bufs, latest = {}, {}
  local original = file.read
  file.read = function(path, from, upto, ...)
    local snap, err, code = original(path, from, upto, ...)
    if snap then
      local f = S.files[snap.stat.ino]
      local want = f and f.data:sub(snap.from + 1, snap.from + #snap.data)
      if want ~= snap.data or snap.stat.size > #f.data then
        error(string.format('a snapshot of %s pairs the stat of ino %d with bytes not of it', path, snap.stat.ino), 0)
      end
      local key = path .. ':' .. snap.stat.ino
      local buf = bufs[key] or ''
      if #buf < snap.from then buf = buf .. string.rep('\0', snap.from - #buf) end
      if upto == nil then
        buf = buf:sub(1, snap.from) .. snap.data
        latest[path] = snap.stat.ino
      elseif #buf < snap.from + #snap.data then
        buf = buf .. snap.data:sub(#buf - snap.from + 1)
      end
      bufs[key] = buf
    end
    return snap, err, code
  end

  -- The comments of the bytes recorded for R's segments (test_reader.lua's
  -- replay_of_read), or nil and why
  local function replay_of_read(R)
    local out = vim.fn.tempname() .. '-replay'
    vim.fn.mkdir(out, 'p')
    for n = 1, R.seg do
      local path = segment.path(dir, n)
      local ino = n == R.seg and R.ino or latest[path]
      local data = bufs[path .. ':' .. tostring(ino)]
      if not data then return nil, 'segment ' .. n .. ' (inode ' .. tostring(ino) .. ') was never read' end
      if n == R.seg then data = data:sub(1, R.offset) end
      if data:find('\0', 1, true) then return nil, 'segment ' .. n .. ' was not read whole' end
      write_bytes(out .. '/' .. segment.name(n), data)
    end
    local got = shape(gen.oracle(out))
    vim.fn.delete(out, 'rf')
    return got
  end

  -- Lines torn by the history are warned about: not this test's output
  local notify = vim.notify
  vim.notify = function() end
  local ok, res = pcall(function()
    steps[1].run(dir)
    S.mirror(dir, steps[1])
    local header = read_bytes(segment.path(dir, 1)):match('^[^\n]*\n')
    local journal_id = log.header_of(header).journal_id
    local seen = {}
    local function seen_of(path)
      seen[path] = seen[path] or {}
      return seen[path]
    end
    local editor_done = false

    local function load()
      local events = {}
      local function sink(evs) vim.list_extend(events, evs) end
      local R, err = reader.new(dir, journal_id, sink, seen_of, S.fs)
      return R, err, events
    end
    local function compare(R, events, what)
      local want, why = replay_of_read(R)
      if not want then error(what .. ': ' .. why, 0) end
      local got = fold(header, events)
      if got ~= want then error(what .. ': the events sunk fold to ' .. got .. '\nthe bytes read hold ' .. want, 0) end
      compared = compared + 1
    end

    local plugin = coroutine.create(function()
      local R, events
      local last = false
      while true do
        if editor_done then last = true end
        if type(R) ~= 'table' then
          local err
          R, err, events = load()
          if R == nil then error('reader.new: ' .. tostring(err), 0) end
          if type(R) == 'table' then compare(R, events, 'after reader.new') end
        else
          local r, err = reader.read(R, function(evs) vim.list_extend(events, evs) end)
          if r == nil then error('reader.read: ' .. tostring(err), 0) end
          if r == 'stale' then R = nil else compare(R, events, 'after reader.read') end
        end
        if last then return end
      end
    end)
    local editor = coroutine.create(function()
      for i = 2, #steps do
        coroutine.yield()
        table.insert(S.trace, 'editor step: ' .. steps[i].describe)
        steps[i].run(dir)
        S.mirror(dir, steps[i])
      end
      editor_done = true
    end)
    S.run({ { name = 'plugin', co = plugin }, { name = 'editor', co = editor } })

    -- A fresh reader on the final files gives the oracle's comments
    local R, err, events = load()
    if type(R) ~= 'table' then error('a fresh reader on the final files: ' .. tostring(R) .. ' ' .. tostring(err), 0) end
    local r, rerr = reader.read(R, function(evs) vim.list_extend(events, evs) end)
    if r ~= true then error('a fresh reader read: ' .. tostring(r) .. ' ' .. tostring(rerr), 0) end
    local got, want = fold(header, events), shape(gen.oracle(dir))
    if got ~= want then error('a fresh reader holds ' .. got .. '\nthe oracle ' .. want, 0) end
    return got
  end)
  file.read = original
  vim.notify = notify
  vim.fn.delete(dir, 'rf')
  for _, p in ipairs(vim.fn.glob(dir .. '.tmp.*', true, true)) do os.remove(p) end
  return { ok = ok, err = res, trace = S.trace, result = ok and res or nil, replaced_open = S.replaced_open,
    saw_new = S.saw_new, compared = compared }
end

-- The steps of a trace, one per line, numbered
local function listing(trace)
  local lines = {}
  for i, t in ipairs(trace) do lines[i] = string.format('  %d. %s', i, t) end
  return table.concat(lines, '\n')
end

-- gen.check over race, the failure listing the trace that ran
local function check_race(name, fn)
  local traces = {}
  gen.check(name, function(seed)
    local run = race(seed)
    traces[seed] = run.trace
    if not run.ok then error(run.err, 0) end
    fn(run)
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
end

assert.run_test('property: reader race: git replacing a segment between any two fs calls of the reader', function()
  local replaced_open, saw_new, compared = 0, 0, 0
  check_race('reader race', function(run)
    replaced_open = replaced_open + run.replaced_open
    saw_new = saw_new + run.saw_new
    compared = compared + run.compared
  end)
  assert.truthy(replaced_open > 0, 'some segment was replaced between an open and its read')
  assert.truthy(saw_new > 0, 'some reader opened the new file after it')
  assert.truthy(compared > 0, 'some non-stale call was compared')
end)

assert.run_test('reader race: the same seed gives the same trace and result', function()
  for _, seed in ipairs({ 1, 7, 42 }) do
    local a, b = race(seed), race(seed)
    assert.equals(listing(a.trace), listing(b.trace), 'the same trace on seed ' .. seed)
    assert.equals(tostring(a.result), tostring(b.result), 'the same result on seed ' .. seed)
    assert.equals(a.ok, b.ok, 'the same outcome on seed ' .. seed)
  end
end)

assert.run_test('reader race: a failure gives its seed, the trace that ran and the assertion', function()
  local saved = vim.env.QFR_SEED
  vim.env.QFR_SEED = nil
  local trace
  local ok, err = pcall(gen.check, 'reader race', function(seed)
    local run = race(seed)
    trace = run.trace
    if seed == 4 then error('forced on four', 0) end
  end, { listing = function() return listing(trace) end })
  vim.env.QFR_SEED = saved
  assert.falsy(ok, 'the property failed')
  local prefix = 'reader race: failed on seed 4 (QFR_SEED=4 replays it)\n'
  assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
  assert.truthy(err:find(listing(race(4).trace), 1, true), 'lists the trace that ran')
  assert.equals(err:sub(-#'forced on four'), 'forced on four', 'ends with the assertion')
end)

test_helper.cleanup_test_environment()

return assert
