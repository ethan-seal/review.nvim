-- Tests for the content-addressed snapshot store (snapshots.lua)
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')

print('\nRunning snapshot store tests...')

test_helper.setup_test_environment()
local config = require('review.config')
local snapshots = require('review.snapshots')
local store = require('review.store')

local original_file = config.options.storage_file
local original_dir = config.options.storage_dir

-- Use the per-project mode with storage dir `dir` (a fresh temp dir by default)
local function use_dir(dir)
  dir = dir or (vim.fn.tempname() .. '-snapdir')
  config.options.storage_file = nil
  config.options.storage_dir = dir
  snapshots._clear_cache()
  return dir
end

local function write_bytes(path, bytes)
  local fh = io.open(path, 'wb')
  fh:write(bytes)
  fh:close()
end

local function read_bytes(path)
  local fh = io.open(path, 'rb')
  if not fh then return nil end
  local s = fh:read('*a')
  fh:close()
  return s
end

local function entries(dir)
  local names = {}
  for name in vim.fs.dir(dir) do table.insert(names, name) end
  table.sort(names)
  return names
end

local function same_lines(actual, expected, msg)
  assert.truthy(actual, msg .. ' (got nil)')
  assert.equals(vim.inspect(actual), vim.inspect(expected), msg)
end

assert.run_test('put/get round-trip in <storage_dir>/snapshots', function()
  local dir = use_dir()
  local lines = { 'local x = 1', '', 'return x' }
  local sha, err = snapshots.put(lines)
  assert.equals(err, nil, 'no error')
  assert.equals(sha, snapshots.hash(lines), 'put returns the hash')
  assert.equals(#sha, 64, 'sha256 hex')
  assert.equals(store.snapshots_dir(), vim.fn.fnamemodify(dir, ':p'):gsub('/$', '') .. '/snapshots', 'dir')
  assert.equals(read_bytes(store.snapshots_dir() .. '/' .. sha), 'local x = 1\n\nreturn x\n', 'canonical content')
  snapshots._clear_cache()
  same_lines(snapshots.get(sha), lines, 'read back from disk')
  same_lines(snapshots.get(sha), lines, 'read back from cache')
end)

assert.run_test('identical content is stored once', function()
  use_dir()
  local sha = snapshots.put({ 'a', 'b' })
  assert.equals(snapshots.put({ 'a', 'b' }), sha, 'same sha')
  assert.length(entries(store.snapshots_dir()), 1, 'one file')
end)

assert.run_test('CRLF and a missing final newline hash like LF content', function()
  use_dir()
  local lf = snapshots.hash({ 'one', 'two', 'three' })
  assert.equals(snapshots.hash({ 'one\r', 'two\r', 'three\r' }), lf, 'buffer lines with CR')
  local tmp = vim.fn.tempname()
  write_bytes(tmp, 'one\r\ntwo\r\nthree\r\n')
  assert.equals(snapshots.hash(vim.fn.readfile(tmp)), lf, 'readfile of CRLF')
  -- readfile() keeps the CR of a last line with no NL after it
  write_bytes(tmp, 'one\r\ntwo\r\nthree\r')
  assert.equals(snapshots.hash(vim.fn.readfile(tmp)), lf, 'readfile of CRLF, no final newline')
  write_bytes(tmp, 'one\ntwo\nthree')
  assert.equals(snapshots.hash(vim.fn.readfile(tmp)), lf, 'readfile of LF, no final newline')
  write_bytes(tmp, '\239\187\191one\ntwo\nthree\n')
  assert.equals(snapshots.hash(vim.fn.readfile(tmp)), lf, 'readfile of LF with a BOM')
  os.remove(tmp)

  local sha = snapshots.put({ 'one\r', 'two\r', 'three\r' })
  assert.equals(sha, lf, 'put of CRLF lines')
  assert.equals(read_bytes(store.snapshots_dir() .. '/' .. sha), 'one\ntwo\nthree\n', 'stored as LF')
  assert.length(entries(store.snapshots_dir()), 1, 'one file')
end)

assert.run_test('corrupt snapshot file: get returns nil and warns', function()
  use_dir()
  local sha = snapshots.put({ 'good' })
  local path = store.snapshots_dir() .. '/' .. sha
  write_bytes(path, 'bad\n')
  snapshots._clear_cache()
  local warnings = {}
  local original = vim.notify
  vim.notify = function(msg, level) table.insert(warnings, { msg = msg, level = level }) end
  local got = snapshots.get(sha)
  local again = snapshots.get(sha)
  vim.notify = original
  assert.equals(got, nil, 'corrupt -> nil')
  assert.equals(again, nil, 'still nil')
  assert.length(warnings, 1, 'warned once')
  assert.equals(warnings[1].level, vim.log.levels.WARN, 'a warning')

  -- A truncated file (wrong size) is rewritten by the next put
  assert.equals(snapshots.put({ 'good' }), sha, 'put again')
  same_lines(snapshots.get(sha), { 'good' }, 'repaired')
end)

assert.run_test('missing or malformed sha: get returns nil', function()
  use_dir()
  assert.equals(snapshots.get(snapshots.hash({ 'never stored' })), nil, 'missing')
  assert.equals(snapshots.get('../../etc/passwd'), nil, 'not a sha')
  assert.equals(snapshots.get(nil), nil, 'nil')
end)

assert.run_test('no tmp files left behind', function()
  use_dir()
  for i = 1, 5 do snapshots.put({ 'file ' .. i }) end
  snapshots.put({ 'file 1' })
  for _, name in ipairs(entries(store.snapshots_dir())) do
    assert.matches(name, '^%x+$', 'only sha-named files')
  end
  assert.length(entries(store.snapshots_dir()), 5, 'five snapshots')
end)

assert.run_test('empty content and a single empty line are the same snapshot', function()
  use_dir()
  local sha = snapshots.put({})
  assert.equals(snapshots.put({ '' }), sha, 'same sha')
  same_lines(snapshots.get(sha), { '' }, 'reads back as one empty line')
end)

assert.run_test('the dir is resolved per call; the cache does not cross dirs', function()
  local a = use_dir()
  local sha = snapshots.put({ 'in a' })
  same_lines(snapshots.get(sha), { 'in a' }, 'cached in a')
  use_dir()
  assert.falsy(store.snapshots_dir():find(a, 1, true), 'switched dir')
  assert.equals(snapshots.get(sha), nil, 'not served from a')
  use_dir(a)
  same_lines(snapshots.get(sha), { 'in a' }, 'back in a')
end)

assert.run_test('get returns a copy', function()
  use_dir()
  local sha = snapshots.put({ 'x' })
  local lines = snapshots.get(sha)
  lines[1] = 'changed'
  same_lines(snapshots.get(sha), { 'x' }, 'cache unchanged')
end)

assert.run_test('storage_file: snapshots in <storage_file>.snapshots', function()
  config.options.storage_file = test_helper.storage_file
  config.options.storage_dir = original_dir
  snapshots._clear_cache()
  assert.equals(store.snapshots_dir(), test_helper.storage_file .. '.snapshots', 'dir')
  local sha = snapshots.put({ 'legacy' })
  same_lines(snapshots.get(sha), { 'legacy' }, 'round-trip')
end)

assert.run_test('a dir that cannot be created: put returns nil and a message', function()
  local blocker = vim.fn.tempname() .. '-file'
  write_bytes(blocker, 'x')
  use_dir(blocker .. '/sub')
  local sha, err = snapshots.put({ 'x' })
  assert.equals(sha, nil, 'no sha')
  assert.truthy(type(err) == 'string' and err:find('Could not', 1, true), 'message: ' .. tostring(err))
  os.remove(blocker)
end)

assert.run_test('put rewrites a same-size snapshot with the wrong content', function()
  use_dir()
  local sha = snapshots.put({ 'good' })
  local path = store.snapshots_dir() .. '/' .. sha
  write_bytes(path, 'gooX\n')
  snapshots._clear_cache()
  assert.equals(snapshots.put({ 'good' }), sha, 'same sha')
  snapshots._clear_cache()
  same_lines(snapshots.get(sha), { 'good' }, 'repaired')
  assert.equals(read_bytes(path), 'good\n', 'the bytes on disk')
end)

assert.run_test('lines holding a NUL round-trip as one line each, trailing CRs stripped', function()
  use_dir()
  local lines = { 'a', 'x\ny', 'b\r\nc', 'z', 'cr\r\r', '\n' }
  local sha = snapshots.put(lines)
  snapshots._clear_cache()
  same_lines(snapshots.get(sha), { 'a', 'x\ny', 'b\r\nc', 'z', 'cr', '\n' }, 'one line each (trailing CRs stripped)')
  assert.equals(snapshots.hash(lines), sha, 'hash matches put')
  assert.equals(snapshots.hash({ 'a', 'b\r' }), vim.fn.sha256('a\nb\n'), 'ordinary lines hash as before')
  -- NVIM 0.12 buffers give a NUL as "\0", readfile() as "\n": both hash as
  -- the escape stored before, "\r0"
  assert.equals(snapshots.hash({ 'x\0y' }), snapshots.hash({ 'x\ny' }), 'a NUL as "\\0" or "\\n" hashes alike')
  assert.equals(snapshots.hash({ 'x\ny' }), vim.fn.sha256('x\r0y\r\n'), 'the NUL escape is unchanged')
end)

assert.run_test('canonical is idempotent on what get returns', function()
  use_dir()
  for _, line in ipairs({ 'x\r', 'x\r\r', 'x\r\r\r', 'x\r1', 'a\0\r\r', 'a\nb\r\r', 'a\rb\r\r' }) do
    local label = vim.inspect(line)
    local sha = snapshots.put({ line })
    snapshots._clear_cache()
    local got = snapshots.get(sha)
    assert.equals(snapshots.canonical(got), snapshots.canonical({ line }), 'canonical of ' .. label)
    assert.equals(snapshots.hash(got), sha, 'hash of ' .. label)
  end
  -- A CR CR line stored in the old form, escaped as "x\r1\r", reads back as
  -- the same canonical line as the live "x\r\r"
  local old = 'x\r1\r\n'
  local old_sha = vim.fn.sha256(old)
  write_bytes(store.snapshots_dir() .. '/' .. old_sha, old)
  snapshots._clear_cache()
  local got = snapshots.get(old_sha)
  assert.truthy(got, 'old snapshot read')
  assert.equals(snapshots.canonical(got), snapshots.canonical({ 'x\r\r' }), 'old CR CR snapshot')
end)

assert.run_test('sweep: stale tmp files of dead pids are removed; live-pid and recent ones kept', function()
  local dir = use_dir()
  assert.truthy(store.add({ filename = vim.fn.tempname(), lnum = 1, kind = 'note', body = 'x' }), 'added')
  vim.fn.mkdir(store.snapshots_dir(), 'p')
  local log = require('review.log')
  local dead = 4194303
  while log.pid_alive(dead) and dead > 1 do dead = dead - 1 end
  assert.falsy(log.pid_alive(dead), 'found a dead pid')
  local day_ago = os.time() - 25 * 3600
  local half_hour_ago = os.time() - 1800
  local function plant(path, t)
    write_bytes(path, 'x')
    vim.uv.fs_utime(path, t, t)
    return path
  end
  local snap_dead = plant(store.snapshots_dir() .. '/' .. ('a'):rep(64) .. '.tmp.' .. dead, day_ago)
  local refs_dead = plant(store.events_dir() .. '/000001.refs.tmp.' .. dead, day_ago)
  local create_dead = plant(store.events_dir() .. '.tmp.' .. dead, day_ago)
  local snap_live = plant(store.snapshots_dir() .. '/' .. ('b'):rep(64) .. '.tmp.' .. vim.uv.os_getpid(), day_ago)
  local refs_recent = plant(store.events_dir() .. '/000002.refs.tmp.' .. dead, half_hour_ago)
  local foreign = plant(dir .. '/foreign.tmp.' .. dead, day_ago)

  store.sweep_tmp()
  assert.falsy(vim.uv.fs_stat(snap_dead), 'dead pid in snapshots/: removed')
  assert.falsy(vim.uv.fs_stat(refs_dead), 'dead pid in events/: removed')
  assert.falsy(vim.uv.fs_stat(create_dead), 'dead pid segment temp beside events/: removed')
  assert.truthy(vim.uv.fs_stat(snap_live), 'this process\'s pid: kept')
  assert.truthy(vim.uv.fs_stat(refs_recent), 'under an hour old: kept')
  assert.truthy(vim.uv.fs_stat(foreign), 'a name the plugin does not write in the review dir: kept')
end)

-- An in-repo review on disk, at <fresh dir>/.review, with events/ and
-- local/tmp made (and snapshots/ unless `no_snapshots`), run as its own store
local function repo_review(no_snapshots)
  local root = vim.fn.tempname() .. '-sweeprepo'
  local loc = require('review.store.location').repo_location(root .. '/.review')
  vim.fn.mkdir(loc.events, 'p')
  vim.fn.mkdir(loc.tmp, 'p')
  if not no_snapshots then vim.fn.mkdir(loc.snapshots, 'p') end
  local st = require('review.store.state').new({ review = function() return loc end })
  return root, loc, st
end

-- `n` distinct pids that log.pid_alive says are dead
local function dead_pids(n)
  local log = require('review.log')
  local pids, pid = {}, 4194303
  while #pids < n and pid > 1 do
    if not log.pid_alive(pid) then table.insert(pids, pid) end
    pid = pid - 1
  end
  assert.equals(#pids, n, 'found ' .. n .. ' dead pids')
  return unpack(pids)
end

assert.run_test('sweep: adopt staging dirs of dead pids in local/tmp are removed whole; a live pid\'s and a symlink stay', function()
  local root, loc, st = repo_review()
  local dead, dead_link = dead_pids(2)
  local day_ago = os.time() - 25 * 3600
  local function staging(name)
    local path = loc.tmp .. '/' .. name
    vim.fn.mkdir(path, 'p')
    write_bytes(path .. '/file', 'x')
    vim.uv.fs_utime(path, day_ago, day_ago)
    return path
  end
  local adopt = staging('events.adopt-' .. dead)
  local replaced = staging('events.replaced-' .. dead)
  local live = staging('events.adopt-' .. vim.uv.os_getpid())
  local outside = vim.fn.tempname() .. '-outside'
  vim.fn.mkdir(outside, 'p')
  write_bytes(outside .. '/keep', 'x')
  local link = loc.tmp .. '/events.adopt-' .. dead_link
  assert.truthy(vim.uv.fs_symlink(outside, link), 'the link is made')
  assert.truthy(vim.uv.fs_lutime(link, day_ago, day_ago), 'the link is a day old')

  st:run(store.sweep_tmp)
  assert.falsy(vim.uv.fs_lstat(adopt), 'dead pid\'s adopt staging dir: removed whole')
  assert.falsy(vim.uv.fs_lstat(replaced), 'dead pid\'s replaced staging dir: removed whole')
  assert.truthy(vim.uv.fs_stat(live .. '/file'), 'this process\'s staging dir: kept')
  assert.equals((vim.uv.fs_lstat(link) or {}).type, 'link', 'the symlink: kept')
  assert.truthy(vim.uv.fs_stat(outside .. '/keep'), 'the dir it points at: kept with its file')
  vim.fn.delete(root, 'rf')
  vim.fn.delete(outside, 'rf')
end)

assert.run_test('sweep: a dead pid\'s lock folder beside the lock, an hour old, is removed whole; a live pid\'s, a fresh one and a near-miss name stay', function()
  local log = require('review.log')
  local location = require('review.store.location')
  local day_ago, half_hour_ago = os.time() - 25 * 3600, os.time() - 1800
  local function layout(name)
    if name == 'repo' then return repo_review() end
    local root = vim.fn.tempname() .. '-sweepstd'
    local loc = location.stdpath_location(root)
    vim.fn.mkdir(loc.events, 'p')
    vim.fn.mkdir(loc.snapshots, 'p')
    return root, loc, require('review.store.state').new({ review = function() return loc end })
  end
  for _, name in ipairs({ 'repo', 'stdpath' }) do
    local root, loc, st = layout(name)
    local dead = dead_pids(1)
    assert.falsy(log.pid_alive(dead), name .. ': a dead pid')
    -- A folder with a pid file in it, as a taker killed before its rename leaves it
    local function folder(path, t)
      vim.fn.mkdir(path, 'p')
      write_bytes(path .. '/pid', '123\n')
      vim.uv.fs_utime(path, t, t)
      return path
    end
    vim.fn.mkdir(vim.fn.fnamemodify(loc.lock, ':h'), 'p')
    local gone = folder(loc.lock .. '.0a1b2c3d.tmp.' .. dead, day_ago)
    local live = folder(loc.lock .. '.0a1b2c3e.tmp.' .. vim.uv.os_getpid(), day_ago)
    local fresh = folder(loc.lock .. '.0a1b2c3f.tmp.' .. dead, half_hour_ago)
    local near = {
      folder(loc.lock .. '.0a1b2c3.tmp.' .. dead, day_ago), -- 7 hex
      folder(loc.lock .. '.0a1b2c3g.tmp.' .. dead, day_ago), -- not hex
      folder(loc.lock .. 'x.0a1b2c3d.tmp.' .. dead, day_ago), -- another name
      folder(loc.lock .. '.0a1b2c3d.tmp.' .. dead .. 'x', day_ago), -- no pid
      folder(loc.lock .. '.0a1b2c3d.stale.' .. dead, day_ago), -- not .tmp.
    }
    st:run(store.sweep_tmp)
    assert.falsy(vim.uv.fs_stat(gone), name .. ': dead pid\'s folder: removed whole')
    assert.truthy(vim.uv.fs_stat(live .. '/pid'), name .. ': a running process\'s: kept')
    assert.truthy(vim.uv.fs_stat(fresh .. '/pid'), name .. ': under an hour old: kept')
    for _, path in ipairs(near) do assert.truthy(vim.uv.fs_stat(path .. '/pid'), name .. ': kept: ' .. path) end
    vim.fn.delete(root, 'rf')
  end
end)

assert.run_test('sweep: an in-repo review with no snapshots/ dir sweeps events/ and local/tmp without error', function()
  local root, loc, st = repo_review(true)
  local dead = dead_pids(1)
  local day_ago = os.time() - 25 * 3600
  local function plant(path)
    write_bytes(path, 'x')
    vim.uv.fs_utime(path, day_ago, day_ago)
    return path
  end
  local in_events = plant(loc.events .. '/000001.refs.tmp.' .. dead)
  local in_tmp = plant(loc.tmp .. '/events.tmp.' .. dead)
  assert.falsy(vim.uv.fs_stat(loc.snapshots), 'no snapshots/ dir')
  st:run(store.sweep_tmp)
  assert.falsy(vim.uv.fs_stat(in_events), 'dead pid\'s temp in events/: removed')
  assert.falsy(vim.uv.fs_stat(in_tmp), 'dead pid\'s temp in local/tmp: removed')
  vim.fn.delete(root, 'rf')
end)

-- Two stores on one review (store/state.lua) each have their own cache and warned set

local function two_stores()
  local state = require('review.store.state')
  local loc = require('review.store.location').resolve()
  local function review() return loc end
  return state.new({ review = review }), state.new({ review = review })
end

assert.run_test('one cache per store: a snapshot cached in A is not served to B', function()
  use_dir()
  local a, b = two_stores()
  local sha = snapshots.put({ 'one', 'two' })
  same_lines(a:run(snapshots.get, sha), { 'one', 'two' }, 'A reads it')
  os.remove(store.snapshots_dir() .. '/' .. sha)
  assert.equals(b:run(snapshots.get, sha), nil, 'B has not cached it: nil')
  same_lines(a:run(snapshots.get, sha), { 'one', 'two' }, 'A still has it')
end)

local function sized_store(n)
  local loc = require('review.store.location').resolve()
  return require('review.store.state').new({ review = function() return loc end, snapshot_cache_size = n })
end

assert.run_test('snapshot_cache_size 0: nothing is cached, every get reads the file', function()
  use_dir()
  local st = sized_store(0)
  local sha = snapshots.put({ 'one' })
  same_lines(st:run(snapshots.get, sha), { 'one' }, 'read from the file')
  os.remove(store.snapshots_dir() .. '/' .. sha)
  assert.equals(st:run(snapshots.get, sha), nil, 'file gone, nothing cached: nil')
end)

assert.run_test('snapshot_cache_size 1: getting a second sha evicts the first', function()
  use_dir()
  local st = sized_store(1)
  local a, b = snapshots.put({ 'a' }), snapshots.put({ 'b' })
  same_lines(st:run(snapshots.get, a), { 'a' }, 'a read')
  same_lines(st:run(snapshots.get, b), { 'b' }, 'b read')
  os.remove(store.snapshots_dir() .. '/' .. a)
  os.remove(store.snapshots_dir() .. '/' .. b)
  same_lines(st:run(snapshots.get, b), { 'b' }, 'b still cached')
  assert.equals(st:run(snapshots.get, a), nil, 'a was evicted: nil')
end)

assert.run_test('snapshot_cache_size absent: the store keeps 8', function()
  use_dir()
  local st = sized_store(nil)
  local shas = {}
  for i = 1, 9 do
    shas[i] = snapshots.put({ 'n' .. i })
    st:run(snapshots.get, shas[i])
  end
  for i = 1, 9 do os.remove(store.snapshots_dir() .. '/' .. shas[i]) end
  assert.equals(st:run(snapshots.get, shas[1]), nil, 'the 9th get evicted the 1st')
  same_lines(st:run(snapshots.get, shas[9]), { 'n9' }, 'the latest is cached')
  same_lines(st:run(snapshots.get, shas[2]), { 'n2' }, 'the 2nd is cached')
end)

assert.run_test('warnings per store: a corrupt snapshot warns once in each store', function()
  use_dir()
  local a, b = two_stores()
  local sha = snapshots.put({ 'good' })
  write_bytes(store.snapshots_dir() .. '/' .. sha, 'bad\n')
  local warnings = {}
  local original = vim.notify
  vim.notify = function(msg, level) table.insert(warnings, { msg = msg, level = level }) end
  local ok, err = pcall(function()
    a:run(snapshots.get, sha)
    a:run(snapshots.get, sha)
    assert.length(warnings, 1, 'twice in A: warned once')
    b:run(snapshots.get, sha)
    assert.length(warnings, 2, 'in B: warned once more')
  end)
  vim.notify = original
  if not ok then error(err, 0) end
end)

assert.run_test('atomic_write: over a symlink the link stays and its target holds the new bytes', function()
  local storage = require('review.storage')
  local dir = vim.fn.tempname() .. '-atomic'
  vim.fn.mkdir(dir, 'p')
  local target, link = dir .. '/target', dir .. '/link'
  write_bytes(target, 'old')
  assert.truthy(vim.uv.fs_symlink(target, link), 'the link is made')
  local ok, err = storage.atomic_write(link, 'new')
  assert.truthy(ok, 'written: ' .. tostring(err))
  assert.equals(vim.uv.fs_lstat(link).type, 'link', 'the link is still a link')
  assert.equals(read_bytes(target), 'new', 'its target holds the new bytes')
  vim.fn.delete(dir, 'rf')
end)

assert.run_test('atomic_write: an existing file keeps its mode under a umask', function()
  local storage = require('review.storage')
  local ffi = require('ffi')
  pcall(ffi.cdef, 'unsigned int umask(unsigned int mask);')
  local dir = vim.fn.tempname() .. '-atomic'
  vim.fn.mkdir(dir, 'p')
  local path = dir .. '/file'
  write_bytes(path, 'old')
  assert.truthy(vim.uv.fs_chmod(path, tonumber('666', 8)), 'mode set to 0666')
  local previous = ffi.C.umask(tonumber('022', 8))
  local ok, res, err = pcall(storage.atomic_write, path, 'new')
  ffi.C.umask(previous)
  assert.truthy(ok and res, 'written: ' .. tostring(ok and err or res))
  assert.equals(read_bytes(path), 'new', 'the new bytes')
  assert.equals(bit.band(vim.uv.fs_stat(path).mode, 511), tonumber('666', 8), 'still 0666')
  vim.fn.delete(dir, 'rf')
end)

config.options.storage_file = original_file
config.options.storage_dir = original_dir
snapshots._clear_cache()
test_helper.cleanup_test_environment()

return assert
