-- qfr.lua adopt (store/adopt.lua) on the simulated fs (test/sim_fs.lua): a
-- simulated store adopts an old review planted in the simulator into its
-- own, and touches nothing on the disk. Also the fs's `entries`, on the
-- disk and in the simulator.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')

print('\nRunning simulated adopt tests...')

test_helper.setup_test_environment()

local adopt = require('review.store.adopt')
local file = require('review.file')
local location = require('review.store.location')

local uv = vim.uv or vim.loop

local function data_of(S, path)
  local ino = S.paths[path]
  return ino and S.files[ino].data
end

-- The names under `dir`, each with its kind, sorted by name
local function by_name(entries)
  local out = {}
  for _, e in ipairs(entries) do out[e.name] = e.type end
  return out
end

local SHA_NAMED = ('ab'):rep(32)
local SHA_ORPHAN = ('cd'):rep(32)

local function line(ev) return vim.json.encode(ev) .. '\n' end

-- An add event of a comment with id `id` anchored in the snapshot `sha`
local function add(id, sha)
  return {
    op = 'add', eid = 'n-' .. id, ts = 1,
    comment = {
      id = id, filename = 'a.txt', lnum = 1, end_lnum = 1, kind = 'note', body = 'body ' .. id,
      created_at = 1, anchor = { sha = sha, lnum = 1, end_lnum = 1 },
    },
  }
end

assert.run_test('adopt on a simulated store reads and writes only the simulated fs', function()
  assert.equals(uv.fs_stat('/sim'), nil, '/sim is not on the disk to begin with')
  local S = sim_fs.new(gen.rng(1))
  local log = require('review.log')

  -- The old review: a flat dir with two segments and two snapshots, one of
  -- them named by a comment
  local old = '/sim/old'
  local jid = 'f00dfeedf00dfeed'
  local seg1 = line(log.segment_header(jid, 1)) .. line(add('0000000000000001', SHA_NAMED))
  local seg2 = line(log.segment_header(jid, 2)) .. line(add('0000000000000002', SHA_NAMED))
  S.mkdirs(old .. '/events')
  S.mkdirs(old .. '/snapshots')
  S.bind(old .. '/events/000001.jsonl', seg1)
  S.bind(old .. '/events/000002.jsonl', seg2)
  S.bind(old .. '/snapshots/' .. SHA_NAMED, 'the named snapshot\n')
  S.bind(old .. '/snapshots/' .. SHA_ORPHAN, 'an orphan snapshot\n')

  -- The store's review: flat, per project, under /sim
  local new = '/sim/new'
  local loc = location.stdpath_location(new)
  loc.per_project, loc.root = true, '/sim/project'
  local store = S.new_store(gen.rng(2), 1001, loc)

  local ok, res = store:run(adopt.adopt, old)
  assert.truthy(ok, 'adopted: ' .. tostring(res))
  assert.equals(res, 2, 'two segments')
  assert.equals(data_of(S, new .. '/events/000001.jsonl'), seg1, 'segment 1')
  assert.equals(data_of(S, new .. '/events/000002.jsonl'), seg2, 'segment 2')
  assert.equals(data_of(S, new .. '/snapshots/' .. SHA_NAMED), 'the named snapshot\n', 'the named snapshot')
  assert.equals(data_of(S, new .. '/snapshots/' .. SHA_ORPHAN), nil, 'an orphan is not copied')
  assert.equals(data_of(S, old .. '/events/000001.jsonl'), seg1, 'the old review is untouched')
  for path in pairs(S.paths) do
    assert.falsy(path:find('adopt-', 1, true) or path:find('replaced-', 1, true), 'no staging left: ' .. path)
  end
  assert.equals(uv.fs_stat('/sim'), nil, '/sim is still not on the disk')
end)

assert.run_test('S.new_store: a store given a per-project location adds under its events folder, one given none under M.LOC\'s', function()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs(sim_fs.ROOT)
  local review = require('review.store')
  local segment = require('review.store.segment')
  local abs = vim.fn.fnamemodify(test_helper.create_test_file('line 1\n'), ':p')

  local loc = location.stdpath_location('/sim/new')
  loc.per_project, loc.root = true, '/sim/project'
  local given = S.new_store(gen.rng(2), 1001, loc)
  local none = S.new_store(gen.rng(3), 1002)

  assert.truthy(given:run(review.add, { filename = abs, lnum = 1, kind = 'note', body = 'to the given one' }),
    'the add of the store with a location succeeded')
  assert.truthy(data_of(S, segment.path(loc.events, 1)), 'its add is under its location\'s events folder')
  assert.equals(data_of(S, segment.path(sim_fs.LOC.events, 1)), nil, 'and not under M.LOC\'s')

  assert.truthy(none:run(review.add, { filename = abs, lnum = 1, kind = 'note', body = 'to the default one' }),
    'the add of the store with none succeeded')
  assert.truthy(data_of(S, segment.path(sim_fs.LOC.events, 1)), 'its add is under M.LOC\'s events folder')
  assert.falsy(data_of(S, segment.path(loc.events, 1)):find('to the default one', 1, true), 'not in the other\'s')
end)

assert.run_test('fs.entries lists names with their kinds, on the disk', function()
  local dir = vim.fn.tempname() .. '-entries'
  vim.fn.mkdir(dir .. '/folder', 'p')
  vim.fn.writefile({ 'x' }, dir .. '/plain')
  assert.truthy(uv.fs_symlink(dir .. '/plain', dir .. '/link'), 'a symlink')
  local entries = file.disk.entries(dir)
  assert.length(entries, 3, 'three entries')
  local expected = {}
  local handle = uv.fs_scandir(dir)
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then break end
    expected[name] = kind
  end
  assert.equals(vim.inspect(by_name(entries)), vim.inspect(expected), 'the kinds uv.fs_scandir_next gives')
  assert.equals(expected.plain, 'file', 'a file')
  assert.equals(expected.folder, 'directory', 'a folder')
  assert.equals(expected.link, 'link', 'a symlink')
  local none, err, name = file.disk.entries(dir .. '/missing')
  assert.equals(none, nil, 'a missing dir lists nothing')
  assert.truthy(err, 'with an error')
  assert.equals(name, 'ENOENT', 'and its name')
  vim.fn.delete(dir, 'rf')
end)

assert.run_test('fs.entries lists names with their kinds, in the simulator', function()
  local S = sim_fs.new(gen.rng(1))
  S.mkdirs('/sim/d/folder')
  S.bind('/sim/d/plain', 'x')
  S.bind('/sim/d/folder/inner', 'y')
  local entries = S.fs.entries('/sim/d')
  assert.equals(vim.inspect(by_name(entries)), vim.inspect({ folder = 'directory', plain = 'file' }),
    'file and directory, the nested entry not listed')
  local none, _, name = S.fs.entries('/sim/missing')
  assert.equals(none, nil, 'a missing dir lists nothing')
  assert.equals(name, 'ENOENT', 'and its name')
end)

test_helper.cleanup_test_environment()

return assert
