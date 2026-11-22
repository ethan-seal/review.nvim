-- Properties of syncs, adds and restarts over generated journal histories
-- (test/gen_journal.lua): the steps another Neovim and git take on the
-- journal, with this instance syncing and adding between them where the
-- seed says
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')

print('\nRunning generated journal property tests...')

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

local function write_bytes(path, bytes)
  local fh = io.open(path, 'wb')
  assert.truthy(fh, 'opened ' .. path)
  fh:write(bytes)
  fh:close()
end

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
  capture_notify(function() ok, res, err = pcall(require('quickfix-review.store.sync').sync_data) end)
  migrate.open = original
  if not ok then error('a sync raised: ' .. tostring(res), 0) end
  return res, err, reloads
end

-- The fields of reader R that say where it is, printed
local function where(R)
  return vim.inspect({ seg = R.seg, path = R.path, ino = R.ino, offset = R.offset, lines = R.lines, tail = R.tail,
    sealed = R.sealed })
end

-- `list` (comment records), every field of each, printed
local function shape(list) return vim.inspect(list) end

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

test_helper.remove_storage()
restart()
test_helper.cleanup_test_environment()

return assert
