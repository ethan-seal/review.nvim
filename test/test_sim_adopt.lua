-- qfr.lua adopt (store/adopt.lua) on the simulated fs (test/sim_fs.lua): a
-- simulated store adopts an old review planted in the simulator into its
-- own, and touches nothing on the disk. Also the fs's `entries`, on the
-- disk and in the simulator.
local test_helper = dofile((vim.env.QFR_TEST_ROOT or '.') .. '/test/init.lua')
local assert = dofile(test_helper.root .. '/test/assertions.lua')
local gen = dofile(test_helper.root .. '/test/gen_journal.lua')
local sim_fs = dofile(test_helper.root .. '/test/sim_fs.lua')
local check = dofile(test_helper.root .. '/test/sim_check.lua')

print('\nRunning simulated adopt tests...')

test_helper.setup_test_environment()

local adopt = require('review.store.adopt')
local file = require('review.file')
local location = require('review.store.location')
local log = require('review.log')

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

---------------------------------------------------------------------------
-- The properties: killed adopt, power loss adopt

local lock = require('review.store.lock')
local segment = require('review.store.segment')
local snapshots = require('review.snapshots')

-- The old project's root, and the storage dir its review is in (named by the
-- root, so adopt finds the root among its absolute filenames)
local OLD_ROOT = '/sim/oldproj'
local OLD_DIR = '/sim/data/review/oldproj-' .. vim.fn.sha256(OLD_ROOT):sub(1, 12)
-- The adopting project, its flat storage dir, and its storage dir in the repo
local PROJECT = '/sim/project'
local FLAT_DIR = '/sim/data/review/project-' .. vim.fn.sha256(PROJECT):sub(1, 12)
local REPO_DIR = PROJECT .. '/.review'
local ADOPT_PID, AGAIN_PID = 1001, 1002
local JOURNAL_ID, TARGET_JOURNAL_ID = 'f00dfeedf00dfeed', 'beefbeefbeefbeef'

-- Where the crash is aimed: the first fs call of that kind (see kinds_of)
-- the adopt parks at inside both locks, once it has made `after` of them
-- there; 'any': any call there; 'done': once the adopt is over
local TARGETS = { 'seg_write', 'seg_write', 'staging_rename', 'aside_move', 'renamed', 'aside_rm', 'marker_move',
  'snap_copy', 'snap_copy', 'any', 'any', 'done' }
-- Targets that happen more than once in an adopt: `after` skips some
local REPEATED = { seg_write = 40, snap_copy = 40, any = 200 }
-- What the default seeds must cover: crashes in each kind, and one once the
-- adopt is over
local COVERAGE = { 'seg_write', 'staging_rename', 'aside_move', 'renamed', 'aside_rm', 'marker_move', 'snap_copy',
  'done' }

-- The path a pending fs call is about: its own, or its fd's
local function path_of(S, call)
  if call.path then return call.path end
  local h = call.fd and S.handles[call.fd]
  return h and h.path
end

-- The kinds of the pending fs call `call` of the actor `adopt`, whose pid is
-- `ADOPT_PID`, adopting into `loc` with `staging` its staging dir: only
-- inside both locks (ctx.in_fn), where every kind is: seg_write (a write to
-- a staged segment: its copy, or the rebase appended), staging_rename
-- (renaming staging to the events folder), aside_move (moving an empty
-- journal aside), renamed (the call after the staging rename, before any
-- fsync of it), aside_rm (removing the journal set aside, after the
-- rename), marker_move (moving events/.gitattributes into staging),
-- snap_copy (a write to the temp of a copied snapshot), any (any call there).
-- Notes in ctx.rename_at the call count of the staging rename.
local function kinds_of(S, ctx, call, loc, staging)
  local k = {}
  if not call or not ctx.in_fn.adopt then return k end
  k.any = true
  local path = path_of(S, call)
  local aside = (loc.tmp or loc.dir) .. '/events.replaced-' .. ADOPT_PID
  if call.op == 'write' and path then
    if path:sub(1, #staging + 1) == staging .. '/' and path:match('%d+%.jsonl$') then k.seg_write = true end
    local sha = path:match('/(%x+)%.tmp%.' .. ADOPT_PID .. '$')
    if sha and #sha == 64 then k.snap_copy = true end
  end
  if call.op == 'rename' then
    if call.from == staging and call.to == loc.events then
      k.staging_rename = true
      ctx.rename_at = S.calls.adopt
    elseif call.from == loc.events and call.to == aside then
      k.aside_move = true
    elseif call.from == loc.events .. '/.gitattributes' then
      k.marker_move = true
    end
  end
  if ctx.rename_at then
    if S.calls.adopt == ctx.rename_at + 1 then k.renamed = true end
    if path and path:sub(1, #aside) == aside and S.calls.adopt > ctx.rename_at then k.aside_rm = true end
  end
  return k
end

-- The files in `dir`: path -> bytes
local function files_under(S, dir)
  local out = {}
  for path, ino in pairs(S.paths) do
    if path:sub(1, #dir + 1) == dir .. '/' then out[path] = S.files[ino].data end
  end
  return out
end

-- Plant the old review (durable, as state made before the run is): a flat
-- dir with 1 to 3 segments of seeded comments, anchored in snapshots of
-- seeded lines, and an orphan snapshot no event names. With `with_root`
-- some comments name absolute files under OLD_ROOT, so adopt appends a
-- rebase.
-- Returns: { segs (segment name -> bytes), named (snapshot name -> bytes of
-- those an event names), rebase (whether adopt appends a rebase) }
local function plant_old(S, plan, with_root)
  local snaps, shas = {}, {}
  for _ = 1, plan:int(2, 4) do
    local lines = check.snapshot_lines(plan)
    local sha = snapshots.hash(lines)
    if not snaps[sha] then
      snaps[sha] = snapshots.canonical(lines)
      table.insert(shas, sha)
    end
  end
  local orphan_lines = { 'orphan ' .. plan:hex(8) }
  local orphan = snapshots.hash(orphan_lines)
  S.mkdirs(OLD_DIR .. '/events')
  S.mkdirs(OLD_DIR .. '/snapshots')

  local old = { segs = {}, named = {}, rebase = with_root }
  local id = 0
  for n = 1, plan:int(1, 3) do
    local data = line(log.segment_header(JOURNAL_ID, n))
    for _ = 1, plan:int(1, 3) do
      id = id + 1
      local sha = plan:pick(shas)
      old.named[sha] = snaps[sha]
      local ev = add(string.format('%016x', id), sha)
      -- The first comment of a run with a root names an absolute file
      local file = plan:pick({ 'a.txt', 'sub/b.txt' })
      if with_root and (id == 1 or plan:int(1, 2) == 1) then file = OLD_ROOT .. '/' .. file end
      ev.comment.filename = file
      data = data .. line(ev)
    end
    old.segs[segment.name(n)] = data
    S.bind(segment.path(OLD_DIR .. '/events', n), data)
  end
  for sha, content in pairs(snaps) do S.bind(OLD_DIR .. '/snapshots/' .. sha, content) end
  S.bind(OLD_DIR .. '/snapshots/' .. orphan, snapshots.canonical(orphan_lines))
  return old
end

-- Plant the adopting project's review: `loc` (flat, or in the repo), per
-- project, holding by `state` nothing, an empty journal (a header only) with
-- the in-repo marker, or an events folder holding only the marker; and
-- sometimes one snapshot the old review names already.
-- Returns: loc, the segments planted (segment name -> bytes)
local function plant_target(S, plan, in_repo, state, old)
  local loc = in_repo and location.repo_location(REPO_DIR) or location.stdpath_location(FLAT_DIR)
  loc.per_project, loc.root = true, PROJECT
  S.mkdirs(PROJECT)
  local planted = {}
  if state ~= 'none' then
    S.mkdirs(loc.events)
    if in_repo then S.bind(loc.events .. '/.gitattributes', location.GITATTRIBUTES) end
    if state == 'empty' then
      local data = line(log.segment_header(TARGET_JOURNAL_ID, 1))
      planted[segment.name(1)] = data
      S.bind(segment.path(loc.events, 1), data)
    end
  else
    S.mkdirs(plan:pick({ loc.dir, PROJECT }))
  end
  if plan:int(1, 3) == 1 then
    local sha = next(old.named)
    S.mkdirs(loc.snapshots)
    S.bind(loc.snapshots .. '/' .. sha, old.named[sha])
  end
  return loc, planted
end

-- Which of the three the target's journal is, reading the simulator's bytes:
-- 'old' (the segments planted), 'none', or 'adopted' (the old segments byte
-- for byte, the last with a rebase appended when adopt appends one).
-- Raises on anything else.
local function target_state(S, loc, old, planted)
  local segs = {}
  for path, ino in pairs(S.paths) do
    local n = path:match('^' .. vim.pesc(loc.events) .. '/(%d+%.jsonl)$')
    if n then segs[n] = S.files[ino].data end
  end
  if next(segs) == nil then return 'none' end
  if next(planted) ~= nil and vim.deep_equal(segs, planted) then return 'old' end
  local names = vim.tbl_keys(old.segs)
  table.sort(names)
  if #names ~= vim.tbl_count(segs) then
    error(string.format('the target holds %d segments, neither its old journal nor the %d adopted', vim.tbl_count(segs),
      #names), 0)
  end
  for i, name in ipairs(names) do
    local got, want = segs[name], old.segs[name]
    if got == nil then error('the target lacks the adopted segment ' .. name, 0) end
    if i == #names and old.rebase then
      local rest = got:sub(1, #want) == want and got:sub(#want + 1) or ''
      local ok, ev = pcall(vim.json.decode, rest:sub(1, -2))
      if rest:sub(-1) ~= '\n' or rest:find('\n') ~= #rest or not ok or ev.op ~= 'rebase' or ev.from_root ~= OLD_ROOT then
        error('the target\'s segment ' .. name .. ' is the old one plus ' .. vim.inspect(rest) .. ', not a rebase', 0)
      end
    elseif got ~= want then
      error('the target\'s segment ' .. name .. ' differs from the old review\'s', 0)
    end
  end
  return 'adopted'
end

-- Raise unless every snapshot an event of the old review names is in the
-- target's snapshots, holding its bytes
local function check_copied(S, loc, old, what)
  for sha, content in pairs(old.named) do
    if data_of(S, loc.snapshots .. '/' .. sha) ~= content then
      error(what .. ': the snapshot ' .. sha .. ' an adopted event names is missing or differs', 0)
    end
  end
end

-- Raise unless the old review's files are as `before` (files_under) left
-- them, its lock files aside: no file is missing, changed or new
local function check_old_unchanged(S, before)
  local after = files_under(S, OLD_DIR)
  for path, data in pairs(before) do
    if after[path] ~= data then error('the old review\'s ' .. path .. ' changed or is gone', 0) end
  end
  for path in pairs(after) do
    local first = path:sub(#OLD_DIR + 2):match('^[^/]+')
    local lock_file = first == 'journal.lock' or first:find('^lock') ~= nil
    if before[path] == nil and not lock_file then error('the old review gained ' .. path, 0) end
  end
end

-- One run of `seed`: an old flat review (with absolute filenames under its
-- root in some runs) and a per-project target (flat or in the repo, holding
-- nothing or an empty journal), an adopt crashed at a seeded call inside
-- both locks, the process killed or the power cut (`cut`); then a second
-- adopt by another Neovim, and the checks.
-- Returns { trace, err, covered (the COVERAGE keys the run covered) }
local function run(seed, cut)
  local mult = cut and 37 or 31
  local plan = gen.rng(seed * mult + 2)
  local S = sim_fs.new(gen.rng(seed * mult + 1))
  local res = { trace = S.trace, covered = {} }
  local in_repo = plan:int(1, 2) == 1
  local with_root = plan:int(1, 2) == 1
  local state = plan:pick({ 'none', 'empty', 'empty', 'marker' })
  local target = plan:pick(TARGETS)
  local after = REPEATED[target] and plan:int(0, REPEATED[target]) or 0
  local boot_ms = plan:pick({ 13000, 60000 })
  table.insert(S.trace, string.format('plan: %s at %s after %d calls inside the locks; target %s %s; %s',
    cut and 'cut the power' or 'kill the adopt', target, after, in_repo and 'in the repo' or 'flat',
    state == 'marker' and not in_repo and 'none' or state, with_root and 'with a rebase' or 'no rebase'))

  local old = plant_old(S, plan, with_root)
  local loc, planted = plant_target(S, plan, in_repo, state, old)
  local staging = (loc.tmp or loc.dir) .. '/events.adopt-' .. ADOPT_PID
  local before = files_under(S, OLD_DIR)
  local store = S.new_store(gen.rng(seed * mult + 3), ADOPT_PID, loc)
  local ctx = { in_fn = {}, depth = {} }
  local warned = false

  -- Instruments: the locked function of the old review's lock, the second
  -- of the two locks adopt holds, so `in_fn` is where both are held
  local orig = { with_lock = lock.with_lock, committable = location.committable, notify = vim.notify }
  lock.with_lock = function(l, fn, st, fs)
    local me = S.actor
    if not me then return orig.with_lock(l, fn, st, fs) end
    return orig.with_lock(l, function()
      ctx.depth[me] = (ctx.depth[me] or 0) + 1
      if ctx.depth[me] == 2 then ctx.in_fn[me] = true end
      local fr = vim.F.pack_len(pcall(fn))
      if ctx.depth[me] == 2 then ctx.in_fn[me] = nil end
      ctx.depth[me] = ctx.depth[me] - 1
      if not fr[1] then error(fr[2], 0) end
      return unpack(fr, 2, fr.n)
    end, st, fs)
  end
  -- The repo commits every file
  if in_repo then location.committable = function() return true end end
  vim.notify = function(_, level)
    if level and level >= vim.log.levels.WARN then warned = true end
  end

  local result
  local function adopt_as(name, st, pid_label)
    local out
    S.run({ { name = name, store = st, co = coroutine.create(function()
      table.insert(S.trace, name .. ' adopt ' .. OLD_DIR .. ' (' .. pid_label .. ')')
      out = vim.F.pack_len(adopt.adopt(OLD_DIR))
    end) } })
    return out
  end

  -- The crash: at the first call of the target kind once `after` calls are
  -- parked at inside the locks, or once the adopt is over
  local base
  S.on_step = function()
    if ctx.crashed then return end
    local a = S.actors.adopt
    if not a then return end
    local done = coroutine.status(a.co) == 'dead'
    local k = kinds_of(S, ctx, S.pending.adopt, loc, staging)
    if ctx.in_fn.adopt and not base then base = S.calls.adopt or 0 end
    if not done and not (k[target] and (S.calls.adopt or 0) - (base or 0) >= after) then return end
    for kind in pairs(k) do res.covered[kind] = true end
    if done then res.covered.done = true end
    ctx.crashed = true
    if cut then S.power_loss(boot_ms) else S.kill('adopt') end
  end

  local ok, err = pcall(function()
    result = adopt_as('adopt', store, 'the first')
    S.on_step = nil
    if not ctx.crashed then error('the adopt was never crashed', 0) end
    table.insert(S.trace, 'the first adopt ' .. (result and string.format('returned %s%s', tostring(result[1]),
      warned and ' with a warning' or '') or 'did not return'))
    if result and not result[1] then error('the first adopt was refused: ' .. tostring(result[2]), 0) end

    -- After the crash: the project holds its old review, none, or all of the
    -- adopted one, whole snapshots, and the old review is as it was
    local seen = target_state(S, loc, old, planted)
    check.check_snapshots(S, loc.snapshots)
    check_old_unchanged(S, before)
    -- An adopt that reported done without a warning kept its journal and snapshots
    if result and not warned then
      if seen ~= 'adopted' then error('the adopt reported done, but the target holds ' .. seen, 0) end
      check_copied(S, loc, old, 'the adopt reported done')
    end

    -- A second adopt, by another Neovim, finishes the job, or is refused for
    -- the adopted review
    local again = adopt_as('again', S.new_store(gen.rng(seed * mult + 4), AGAIN_PID, loc), 'the second')
    local reason = tostring(again[2])
    table.insert(S.trace, string.format('the second adopt returned %s %s', tostring(again[1]), again[1] and '' or reason))
    if not again[1] and not (seen == 'adopted' and reason:find('already has a review', 1, true)) then
      error('the second adopt was refused: ' .. reason, 0)
    end
    if target_state(S, loc, old, planted) ~= 'adopted' then error('after the second adopt the target holds no adopted review', 0) end
    check.check_snapshots(S, loc.snapshots)
    check_old_unchanged(S, before)
    if again[1] then check_copied(S, loc, old, 'after the second adopt') end
  end)
  lock.with_lock, location.committable, vim.notify = orig.with_lock, orig.committable, orig.notify
  S.on_step, S.only = nil, nil
  if not ok then res.err = err end
  return res
end

local function listing(trace)
  local lines = {}
  for i, t in ipairs(trace) do lines[i] = string.format('  %d. %s', i, t) end
  return table.concat(lines, '\n')
end

-- The properties below hold for any crash of an adopt, and are checked over
-- seeded runs.
-- Property. After a Neovim adopting a review is killed at any fs call inside
-- the locks, with no cleanup, no snapshot is left half-saved (every file in
-- snapshots/ named by 64 hex digits hashes to its name), and the project
-- holds its old journal, none, or all of the adopted one (the old segments
-- byte for byte, plus the appended rebase); the old review's files are
-- unchanged, its lock files aside; an adopt that reported done kept its
-- journal and the snapshots its events name; and a second adopt after the
-- kill finishes the job, or is refused because the adopted review is there.
-- Not covered: the snapshots an adopt killed after its rename never
-- copied, the folders it leaves behind, and its temp files.
assert.run_test('property: killed adopt: after an adopt is killed at any step, the project holds its old review, none, or all of the adopted one, and no snapshot is half saved', function()
  local traces, seen = {}, {}
  gen.check('killed adopt', function(seed)
    local r = run(seed, false)
    traces[seed] = r.trace
    if r.err then error(r.err, 0) end
    for k in pairs(r.covered) do seen[k] = (seen[k] or 0) + 1 end
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
  if (vim.env.QFR_SEED or '') == '' then
    for _, k in ipairs(COVERAGE) do
      assert.truthy((seen[k] or 0) > 0, 'some run covered ' .. k .. ': ' .. vim.inspect(seen))
    end
  end
end)

-- Property. After the power is cut at any fs call of an adopt inside the
-- locks, and the machine reboots, the same holds as after a kill (see
-- 'killed adopt'), over what the disk keeps (test/sim_fs.lua S.power_loss:
-- only fsynced changes for certain): in particular an adopt that reported
-- done without a warning kept its journal and snapshots.
assert.run_test('property: power loss adopt: after the power is cut at any step of an adopt, the project holds its old review, none, or all of the adopted one, and no snapshot is half saved', function()
  local traces, seen = {}, {}
  gen.check('power loss adopt', function(seed)
    local r = run(seed, true)
    traces[seed] = r.trace
    if r.err then error(r.err, 0) end
    for k in pairs(r.covered) do seen[k] = (seen[k] or 0) + 1 end
  end, { listing = function(seed) return listing(traces[seed] or {}) end })
  if (vim.env.QFR_SEED or '') == '' then
    for _, k in ipairs(COVERAGE) do
      assert.truthy((seen[k] or 0) > 0, 'some run covered ' .. k .. ': ' .. vim.inspect(seen))
    end
  end
end)

assert.run_test('killed adopt and power loss adopt: the same seed gives the same trace', function()
  for _, cut in ipairs({ false, true }) do
    for _, seed in ipairs({ 1, 9 }) do
      assert.equals(listing(run(seed, cut).trace), listing(run(seed, cut).trace), 'seed ' .. seed)
    end
  end
end)

assert.run_test('killed adopt and power loss adopt: a failure gives its seed, the steps that ran with the kill or the cut among them, and the assertion', function()
  local saved = vim.env.QFR_SEED
  vim.env.QFR_SEED = nil
  for _, case in ipairs({
    { name = 'killed adopt', cut = false, step = '%d+%. kill adopt at ' },
    { name = 'power loss adopt', cut = true, step = '%d+%. power loss: the power is cut' },
  }) do
    local trace
    local ok, err = pcall(gen.check, case.name, function(seed)
      trace = run(seed, case.cut).trace
      if seed == 4 then error('forced on four', 0) end
    end, { listing = function() return listing(trace) end })
    assert.falsy(ok, case.name .. ': the property failed')
    local prefix = case.name .. ': failed on seed 4 (QFR_SEED=4 replays it)\n'
    assert.equals(err:sub(1, #prefix), prefix, 'starts with the name and the seed')
    assert.truthy(err:find(listing(run(4, case.cut).trace), 1, true), 'lists the steps that ran')
    assert.truthy(err:find(case.step), 'the crash among them')
    assert.equals(err:sub(-#'forced on four'), 'forced on four', 'ends with the assertion')
  end
  vim.env.QFR_SEED = saved
end)

test_helper.cleanup_test_environment()

return assert
