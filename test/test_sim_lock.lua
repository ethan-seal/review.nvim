-- The simulated fs's locks (test/sim_fs.lua) against the disk: seeded
-- sequences of flock calls on up to three open file descriptions of one
-- file, and of the mkdir lock's calls on a lock dir holding a pid file, run
-- through file.disk in this process and on the simulated fs, give the same
-- result and errno at every step
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated lock tests...')

test_helper.setup_test_environment()

local file = require('quickfix-review.file')
-- Declares flock for LuaJIT's FFI, which file.disk.flock calls
require('quickfix-review.store.lock')

local LOCK_EX_NB, LOCK_UN = 6, 8
local SLOTS, LENGTH = 3, 40

-- The steps of `seed`, in the paths under `base`: { what, describe, slot }
-- or { what, path(s) }. Slots are only flock'ed or closed while open, as
-- lock.lua does.
local function steps(seed, base)
  local rng = gen.rng(seed * 7 + 3)
  local F, L, A = base .. '/journal.lock', base .. '/lock', base .. '/lock.aside'
  local open, out = {}, {}
  local dir_steps = {
    { what = 'mkdir', path = L }, { what = 'rmdir', path = L }, { what = 'rmdir', path = A },
    { what = 'pid', path = L .. '/pid' }, { what = 'unlink', path = L .. '/pid' },
    { what = 'unlink', path = A .. '/pid' }, { what = 'rename', path = L, to = A },
    { what = 'rename', path = A, to = L },
  }
  for _ = 1, LENGTH do
    local step
    if rng:int(1, 2) == 1 then
      local k = rng:int(1, SLOTS)
      if not open[k] then
        step = { what = 'open', slot = k, path = F }
        open[k] = true
      else
        step = { what = rng:pick({ 'lock', 'lock', 'unlock', 'close' }), slot = k }
        if step.what == 'close' then open[k] = nil end
      end
    else
      step = rng:pick(dir_steps)
    end
    table.insert(out, step)
  end
  for k in pairs(open) do table.insert(out, { what = 'close', slot = k }) end
  return out
end

local function describe(step, base)
  local function rel(p) return p and p:sub(#base + 2) end
  if step.slot then return string.format('%s description %d', step.what, step.slot) end
  return step.what .. ' ' .. rel(step.path) .. (step.to and (' ' .. rel(step.to)) or '')
end

-- Run `list` through `fs`; the result of each step as one string
local function run(fs, list)
  local fds, out = {}, {}
  local function uv_result(ok, _, code) return ok and 'ok' or tostring(code) end
  for i, step in ipairs(list) do
    local r
    if step.what == 'open' then
      local fd, _, code = fs.open(step.path, 'a', 420)
      fds[step.slot] = fd
      r = fd and 'ok' or tostring(code)
    elseif step.what == 'close' then
      r = uv_result(fs.close(fds[step.slot]))
      fds[step.slot] = nil
    elseif step.what == 'lock' or step.what == 'unlock' then
      local ok, errno = fs.flock(fds[step.slot], step.what == 'lock' and LOCK_EX_NB or LOCK_UN)
      r = tostring(ok) .. (ok and '' or (' errno ' .. tostring(errno)))
    elseif step.what == 'pid' then
      local fd, _, code = fs.open(step.path, 'w', 420)
      if fd then
        local n = fs.write(fd, '123\n', 0)
        fs.close(fd)
        r = 'wrote ' .. tostring(n)
      else
        r = tostring(code)
      end
    elseif step.what == 'mkdir' then
      r = uv_result(fs.mkdir(step.path, 448))
    elseif step.what == 'rmdir' then
      r = uv_result(fs.rmdir(step.path))
    elseif step.what == 'unlink' then
      r = uv_result(fs.unlink(step.path))
    elseif step.what == 'rename' then
      r = uv_result(fs.rename(step.path, step.to))
    end
    out[i] = r
  end
  for _, fd in pairs(fds) do fs.close(fd) end
  return out
end

-- The disk's and the simulation's results of `seed`, and its steps
local function compare(seed)
  local base = vim.fn.tempname() .. '-simlock'
  vim.fn.mkdir(base, 'p')
  local list = steps(seed, base)
  local ok, disk = pcall(run, file.disk, list)
  vim.fn.delete(base, 'rf')
  if not ok then error(disk, 0) end
  local S = sim_fs.new(gen.rng(seed))
  S.mkdirs(base)
  local sim = run(S.fs, list)
  return disk, sim, list, base
end

local function listing(seed)
  local disk, sim, list, base = compare(seed)
  local lines = {}
  for i, step in ipairs(list) do
    lines[i] = string.format('  %d. %s: disk %s, sim %s', i, describe(step, base), disk[i], sim[i])
  end
  return table.concat(lines, '\n')
end

assert.run_test('property: sim lock: flock, mkdir, rmdir and rename give the disk\'s results', function()
  local contended, busy = 0, 0
  gen.check('sim lock', function(seed)
    local disk, sim, list, base = compare(seed)
    for i, step in ipairs(list) do
      if disk[i] ~= sim[i] then
        error(string.format('step %d (%s): disk %s, sim %s', i, describe(step, base), disk[i], sim[i]), 0)
      end
      if step.what == 'lock' and disk[i] ~= 'true' then contended = contended + 1 end
      if step.what == 'mkdir' and disk[i] == 'EEXIST' then busy = busy + 1 end
    end
  end, { listing = listing })
  assert.truthy(contended > 0, 'some flock was contended')
  assert.truthy(busy > 0, 'some mkdir found the lock dir')
end)

test_helper.cleanup_test_environment()

return assert
