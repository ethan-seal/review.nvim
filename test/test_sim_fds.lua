-- Opens failing at a descriptor limit on the simulated fs
-- (test/sim_fs.lua): a Neovim at its open-file limit (EMFILE), or the
-- machine at its own (ENFILE), fails every open until the limit lifts; the
-- review the stores keep is then checked over seeded runs.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated descriptor limit tests...')

test_helper.setup_test_environment()

local DIR = sim_fs.ROOT .. '/files'

---------------------------------------------------------------------------
-- The simulator's descriptor limit, by example

-- The simulation with its repo and a folder of files made
local function new_sim()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(DIR)
  return S
end

-- Run each fn(S) as an actor of its own, named by its key ('a', 'b': the
-- actors' order is the key order), to the end
local function run_actors(S, fns)
  local names = vim.tbl_keys(fns)
  table.sort(names)
  local actors = {}
  for _, n in ipairs(names) do
    table.insert(actors, { name = n, co = coroutine.create(function() fns[n](S) end) })
  end
  S.run(actors)
end

-- What an open must leave as it was: the clock, the next inode and
-- descriptor, the folder's stamps, its entries and the open descriptors
local function fingerprint(S)
  local d = S.dirs[DIR]
  local fds = vim.tbl_keys(S.handles)
  table.sort(fds)
  local paths = vim.tbl_keys(S.paths)
  table.sort(paths)
  return vim.inspect({ now = S.now_ns, ino = S.next_ino, fd = S.next_fd, mtime = d.mtime, ctime = d.ctime,
    fds = fds, paths = paths })
end

assert.run_test('sim fds: a victim at limit 0: its create-open fails EMFILE, makes no file and moves no stamp or clock', function()
  local S = new_sim()
  S.limit_fds(0, 100, 'a')
  local before, r = fingerprint(S), nil
  run_actors(S, { a = function(S)
    r = vim.F.pack_len(S.fs.open(DIR .. '/new', 'wx', 420))
  end })
  assert.equals(r[1], nil, 'no descriptor')
  assert.equals(r[3], 'EMFILE', 'the code')
  assert.equals(r[2], 'EMFILE: ' .. DIR .. '/new', 'the code and the path')
  assert.falsy(S.paths[DIR .. '/new'], 'no file is made')
  assert.equals(fingerprint(S), before, 'no stamp, clock, inode or descriptor moved')
  assert.length(S.fd_failures, 1, 'the failed open is recorded')
  assert.equals(vim.inspect(S.fd_failures[1]),
    vim.inspect({ actor = 'a', path = DIR .. '/new', flags = 'wx', code = 'EMFILE' }), 'with its actor, path, flags and code')
  local text = table.concat(S.trace, '\n')
  assert.truthy(text:find('a open new wx -> EMFILE', 1, true), 'traced: ' .. text)
end)

assert.run_test('sim fds: at limit 1 holding one descriptor, the second open fails, a read on the first works, and after a close an open succeeds', function()
  local S = new_sim()
  S.bind(DIR .. '/one', 'hello\n')
  S.bind(DIR .. '/two', 'world\n')
  S.limit_fds(1, 100, 'a')
  local seen = {}
  run_actors(S, { a = function(S)
    local fs = S.fs
    seen.first = fs.open(DIR .. '/one', 'r', 0)
    seen.second = vim.F.pack_len(fs.open(DIR .. '/two', 'r', 0))
    seen.read = fs.read(seen.first, 100, 0)
    seen.fstat = fs.fstat(seen.first)
    seen.flock = fs.flock(seen.first, 6)
    seen.fsync = fs.fsync(seen.first)
    seen.closed = fs.close(seen.first)
    seen.third = fs.open(DIR .. '/two', 'r', 0)
  end })
  assert.truthy(seen.first, 'the first open succeeds')
  assert.equals(seen.second[1], nil, 'the second fails')
  assert.equals(seen.second[3], 'EMFILE', 'with EMFILE')
  assert.equals(seen.read, 'hello\n', 'a read on the first works')
  assert.equals(seen.fstat.size, 6, 'so does an fstat')
  assert.truthy(seen.flock, 'a flock')
  assert.truthy(seen.fsync, 'an fsync')
  assert.truthy(seen.closed, 'and a close')
  assert.truthy(seen.third, 'after the close an open succeeds')
end)

assert.run_test('sim fds: a directory descriptor counts, and the limit is checked before the path', function()
  local S = new_sim()
  S.limit_fds(1, 100, 'a')
  local seen = {}
  run_actors(S, { a = function(S)
    seen.dir = S.fs.open(DIR, 'r', 0)
    seen.missing = vim.F.pack_len(S.fs.open(DIR .. '/missing', 'r', 0))
    seen.create = vim.F.pack_len(S.fs.open(DIR .. '/made', 'w', 420))
  end })
  assert.truthy(seen.dir, 'the directory opens')
  assert.equals(seen.missing[3], 'EMFILE', 'a missing path fails EMFILE, not ENOENT')
  assert.equals(seen.create[3], 'EMFILE', 'a create fails EMFILE')
  assert.falsy(S.paths[DIR .. '/made'], 'and makes no file')
end)

assert.run_test('sim fds: only the victim fails, counting only its own descriptors', function()
  local S = new_sim()
  S.bind(DIR .. '/f', 'x\n')
  S.limit_fds(1, 100, 'a')
  local seen = {}
  run_actors(S, {
    a = function(S)
      seen.a1 = S.fs.open(DIR .. '/f', 'r', 0)
      seen.a2 = vim.F.pack_len(S.fs.open(DIR .. '/f', 'r', 0))
    end,
    b = function(S)
      seen.b1 = S.fs.open(DIR .. '/f', 'r', 0)
      seen.b2 = S.fs.open(DIR .. '/f', 'r', 0)
    end,
  })
  assert.truthy(seen.a1, 'the victim\'s first open succeeds')
  assert.equals(seen.a2[3], 'EMFILE', 'its second fails')
  assert.truthy(seen.b1 and seen.b2, 'another actor\'s opens succeed')
end)

assert.run_test('sim fds: with no victim, ENFILE fails another actor\'s open while all actors together hold the limit', function()
  local S = new_sim()
  S.bind(DIR .. '/f', 'x\n')
  S.limit_fds(1, 100)
  local seen = {}
  local held = false
  run_actors(S, {
    a = function(S)
      seen.a = S.fs.open(DIR .. '/f', 'r', 0)
      held = true
    end,
    b = function(S)
      while not held do coroutine.yield() end
      seen.b = vim.F.pack_len(S.fs.open(DIR .. '/f', 'r', 0))
    end,
  })
  assert.truthy(seen.a, 'the first open, with none held, succeeds')
  assert.equals(seen.b[1], nil, 'the other actor\'s open fails')
  assert.equals(seen.b[3], 'ENFILE', 'with ENFILE')
  assert.equals(S.fd_failures[1].actor, 'b', 'recorded with its actor')
end)

assert.run_test('sim fds: after the limit\'s time the opens succeed, and a power cut clears it', function()
  local S = new_sim()
  S.bind(DIR .. '/f', 'x\n')
  local st = S.new_store(gen.rng(2), 1001)
  S.limit_fds(0, 5, 'a')
  local seen = {}
  S.run({ { name = 'a', store = st, co = coroutine.create(function()
    seen.during = vim.F.pack_len(S.fs.open(DIR .. '/f', 'r', 0))
    st.services.wait(10)
    seen.after = S.fs.open(DIR .. '/f', 'r', 0)
  end) } })
  assert.equals(seen.during[3], 'EMFILE', 'fails during the limit')
  assert.truthy(seen.after, 'succeeds after its 5 ms')

  S.limit_fds(0, 100, 'b')
  S.power_loss()
  assert.equals(S.fd_limit, nil, 'a power cut clears the limit')
  local ok
  S.run({ { name = 'b', co = coroutine.create(function() ok = S.fs.open(DIR .. '/f', 'r', 0) end) } })
  assert.truthy(ok, 'an open after the cut succeeds')
end)

test_helper.cleanup_test_environment()

return assert
