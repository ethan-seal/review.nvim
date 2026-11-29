-- Checks of a simulated review (test/sim_fs.lua), and helpers for its seeded
-- runs, shared by the simulated tests (test_sim_*.lua): the trace listing,
-- the comments its files hold, what a lock attempt meets and how it must
-- end, the locked function tracked. Each takes the simulation `S`, and what
-- the caller keeps: its context, the trace label.
local M = {}

local root = vim.env.QFR_TEST_ROOT
local gen = dofile(root .. '/test/gen_journal.lua')
local sim_fs = dofile(root .. '/test/sim_fs.lua')
local segment = require('review.store.segment')
local snapshots = require('review.snapshots')
local context = require('review.context')
local storage = require('review.storage')
local lock = require('review.store.lock')

local LOC = sim_fs.LOC

-- store/lock.lua's WAIT_MS: today's behaviour, which the lock checks expect
M.WAIT_NS = 1000 * 1e6

-- The error of a lock attempt that timed out on the lock of the review `loc`
function M.timed_out(loc) return 'Timed out waiting for the lock ' .. loc.lock end
M.TIMED_OUT = M.timed_out(LOC)

-- The bytes of the file at `path` in `S`, or nil
function M.data_of(S, path)
  local ino = S.paths[path]
  return ino and S.files[ino].data
end

-- The steps of a seeded run's trace, one per line, numbered
function M.listing(trace)
  local lines = {}
  for i, t in ipairs(trace) do lines[i] = string.format('  %d. %s', i, t) end
  return table.concat(lines, '\n')
end

-- The path a pending fs call is about: its own, or its fd's
function M.path_of(S, call)
  if call.path then return call.path end
  local h = call.fd and S.handles[call.fd]
  return h and h.path
end

-- The temp of the segment a store of pid `pid` creates: in the review's
-- local/tmp, never beside the events dir
function M.seg_tmp(pid) return LOC.tmp .. '/events.tmp.' .. pid end

-- Wrap lock.with_lock to set, in ctx, `inside` (actor name -> true) for the
-- actors in an outermost call and `in_fn` for those in its locked function,
-- and to flag two actors in the locked function at once: ctx.violation is
-- the first time, also traced. after(me, r) (optional) is called after each
-- outermost call of the actor `me`, with the packed results of the call
-- (pcall's first). Returns: the function that undoes the wrap
function M.track_locked(S, ctx, after)
  local orig = lock.with_lock
  lock.with_lock = function(loc, fn, st, fs)
    local me = S.actor
    if not me or ctx.inside[me] then return orig(loc, fn, st, fs) end
    ctx.inside[me] = true
    local r = vim.F.pack_len(pcall(orig, loc, function()
      for other in pairs(ctx.in_fn) do
        if other ~= me and not ctx.violation then
          ctx.violation = string.format('%s and %s are both in the locked function', other, me)
          table.insert(S.trace, 'VIOLATION: ' .. ctx.violation)
        end
      end
      ctx.in_fn[me] = true
      local fr = vim.F.pack_len(pcall(fn))
      ctx.in_fn[me] = nil
      if not fr[1] then error(fr[2], 0) end
      return unpack(fr, 2, fr.n)
    end, st, fs))
    ctx.inside[me] = nil
    if after then after(me, r) end
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end
  return function() lock.with_lock = orig end
end

-- The comments gen.oracle folds from the segments of the simulated review
-- `loc` (default M.LOC's), as they are now (written to a scratch dir)
function M.oracle(S, loc)
  loc = loc or LOC
  local dir = vim.fn.tempname() .. '-oracle'
  vim.fn.mkdir(dir, 'p')
  for _, n in ipairs(segment.list(loc.events, S.fs)) do
    local fh = io.open(segment.path(dir, n), 'wb')
    fh:write(M.data_of(S, segment.path(loc.events, n)))
    fh:close()
  end
  local got = gen.oracle(dir)
  vim.fn.delete(dir, 'rf')
  return got
end

-- Lines a snapshot is seeded from: drawn with repeats, so stores put the same
-- snapshot; two end in a CR and one holds a NUL, which the canonical form
-- strips or escapes (a plain join would not)
local SNAP_POOL = { 'line 1', 'line 2', 'local x = 1', 'end', 'tab\there', 'cr line\r', 'two crs\r\r', 'nul\0line' }

-- 1 to 3 seeded lines for a snapshot
function M.snapshot_lines(rng)
  local lines = {}
  for i = 1, rng:int(1, 3) do lines[i] = rng:pick(SNAP_POOL) end
  return lines
end

-- Add a note on the file `abs` as the actor `name`, with `body`, tracing it:
-- the body of one that returned success is pushed onto ctx.acked. With
-- ctx.snap_rng (a gen.rng), the note is first anchored in a snapshot of
-- seeded lines, put as an add does (context.anchor, a valid line so the
-- anchor is kept); the body, the sha and the lines of an acknowledged one
-- are pushed onto ctx.acked_snaps.
function M.add(S, ctx, abs, name, body)
  table.insert(S.trace, name .. ' add ' .. body)
  local item = { filename = abs, lnum = 1, kind = 'note', body = body }
  local lines, sha
  if ctx.snap_rng then
    lines = M.snapshot_lines(ctx.snap_rng)
    sha = snapshots.put(lines)
    if sha then
      item.anchor = context.anchor(1, 1, { lines = lines, sha = sha })
      table.insert(S.trace, name .. ' snapshot ' .. sha:sub(1, 8))
    end
  end
  if require('review.store').add(item) then
    table.insert(ctx.acked, body)
    if sha then
      ctx.acked_snaps = ctx.acked_snaps or {}
      table.insert(ctx.acked_snaps, { body = body, sha = sha, lines = lines })
    end
    table.insert(S.trace, name .. ' added ' .. body)
  end
end

-- Raise unless every file in the snapshots folder `dir` named by 64 hex
-- digits hashes to its name, reading the simulator's bytes
function M.check_snapshots(S, dir)
  for path, ino in pairs(S.paths) do
    local name = path:sub(1, #dir + 1) == dir .. '/' and path:sub(#dir + 2)
    if name and #name == 64 and name:match('^%x+$') and vim.fn.sha256(S.files[ino].data) ~= name then
      error('the snapshot ' .. path .. ' does not hash to its name', 0)
    end
  end
end

-- The snapshots of the acknowledged adds in ctx.acked_snaps: a list of
-- { body, sha, lines } (the lines it was saved from), in the order of the adds
function M.acked_snapshots(ctx)
  local out = {}
  for _, a in ipairs(ctx.acked_snaps or {}) do
    table.insert(out, { body = a.body, sha = a.sha, lines = a.lines })
  end
  return out
end

-- The snapshot cache sizes the crash runs draw a store's from: none, one, the default
M.CACHE_SIZES = { 0, 1, 8 }

-- Raise unless snapshots.get, in the store `st`, returns for the sha of
-- every acknowledged snapshot (acked_snapshots) the lines it was saved from
-- (the same in canonical form, which get gives back as saved). The actor
-- `name` traces it. Returns: how many it got
function M.check_gets(S, ctx, name, st)
  local snaps = M.acked_snapshots(ctx)
  if #snaps == 0 then return 0 end
  table.insert(S.trace, name .. ' get ' .. #snaps .. ' snapshots')
  for _, a in ipairs(snaps) do
    local got = st:run(snapshots.get, a.sha)
    if not got then
      error(name .. ' got nothing for the snapshot ' .. a.sha .. ' of the add of "' .. a.body .. '"', 0)
    elseif snapshots.canonical(got) ~= snapshots.canonical(a.lines) then
      error(name .. ' got ' .. vim.inspect(got) .. ' for the snapshot ' .. a.sha .. ' of the add of "' .. a.body
        .. '", saved from ' .. vim.inspect(a.lines), 0)
    end
  end
  return #snaps
end

-- Raise unless every body in ctx.acked (the adds that returned success) is
-- among the comments the simulated journal's files hold (oracle's), and
-- every acknowledged add anchored in a snapshot (ctx.acked_snaps) finds it
-- in the snapshots folder, holding its lines in canonical form (as
-- snapshots.get reads them), and every snapshot there hashes to its name.
-- All of the review ctx.loc (default M.LOC's).
-- Returns: the oracle's comments
function M.check_acked(S, ctx)
  local want_list = M.oracle(S, ctx.loc)
  local bodies = {}
  for _, c in ipairs(want_list) do bodies[c.body] = true end
  for _, body in ipairs(ctx.acked) do
    if not bodies[body] then
      error('the add of "' .. body .. '" returned success, but the files do not hold it', 0)
    end
  end
  for _, a in ipairs(M.acked_snapshots(ctx)) do
    local data = M.data_of(S, (ctx.loc or LOC).snapshots .. '/' .. a.sha)
    if not data then
      error('the add of "' .. a.body .. '" returned success, but its snapshot ' .. a.sha .. ' is missing', 0)
    elseif data ~= snapshots.canonical(a.lines) then
      error('the add of "' .. a.body .. '" returned success, but its snapshot ' .. a.sha
        .. ' holds ' .. vim.inspect(data) .. ', not its lines', 0)
    end
  end
  M.check_snapshots(S, (ctx.loc or LOC).snapshots)
  return want_list
end

-- Track, in ctx.snap_atomic (actor name -> true), the actors inside a
-- storage.atomic_write of a snapshot, so snapshot_kinds can tell the folder
-- fsync after its rename from any other. Returns: the function that undoes it
function M.track_snapshot_writes(S, ctx)
  local orig = storage.atomic_write
  ctx.snap_atomic = {}
  storage.atomic_write = function(path, ...)
    local me = S.actor
    local snaps = (ctx.loc or LOC).snapshots
    local mine = me and path:sub(1, #snaps + 1) == snaps .. '/'
    if mine then ctx.snap_atomic[me] = true end
    local r = vim.F.pack_len(orig(path, ...))
    if mine then ctx.snap_atomic[me] = nil end
    return unpack(r, 1, r.n)
  end
  return function() storage.atomic_write = orig end
end

-- Set in `k` the snapshot kinds of the pending call `call` (about `path`) of
-- the actor `name`, whose pid is `pid`: snap_write (a write to the temp of a
-- snapshot) and snap_renamed (the folder open for the fsync after its
-- temp's rename, the snapshot named but not flushed). Of the review
-- ctx.loc (default M.LOC's).
function M.snapshot_kinds(ctx, name, pid, call, path, k)
  local loc = ctx.loc or LOC
  local sha = call.op == 'write' and path and path:match('^' .. vim.pesc(loc.tmp) .. '/(%x+)%.tmp%.' .. pid .. '$')
  if sha and #sha == 64 then
    k.snap_write = true
  end
  if call.op == 'open' and path == loc.snapshots and ctx.snap_atomic and ctx.snap_atomic[name] then
    k.snap_renamed = true
  end
end

-- What a taker `st` meets in the lock of the review `loc` (default M.LOC's):
-- no lock directory, or one naming no pid (a missing pid file, or one that
-- is not a pid and a newline: empty, or torn), the taker's pid, a live
-- store's or a dead one (the digits before the first newline: the rule of
-- store/lock.lua read_pid)
function M.lock_state(S, st, loc)
  loc = loc or LOC
  if not S.dirs[loc.lock] then return { kind = 'free' } end
  local data = M.data_of(S, loc.lock .. '/pid')
  local p = data and tonumber(data:match('^(%d+)\n'))
  if not p then return { kind = 'no pid' } end
  if p == st.services.pid() then return { kind = 'own pid', pid = p } end
  return { kind = S.alive[p] and 'live pid' or 'dead pid', pid = p }
end

-- Record that a clock step lands inside the attempt (covered.step_in_attempt)
-- from now to the call of the returned function, which stops watching
function M.watch_steps(S, covered)
  local step = S.step
  S.step = function(ms)
    covered.step_in_attempt = true
    step(ms)
  end
  return function() S.step = step end
end

-- A lock attempt made alone by `me` after `label` (e.g. 'the kill'), against
-- today's behaviour (store/lock.lua stale, docs/journal.md): it succeeds
-- within its deadline, whatever the clock does inside it, but times out on a
-- lock naming a live store other than the taker (a reused pid).
-- `before` is lock_state's, `t0` the monotonic time at the attempt's start,
-- `r` the packed results of the attempt (pcall's first), `loc` the review
-- whose lock it takes (default M.LOC's).
-- ctx.by_pid (store names by pid) is read; ctx.blocker is set to
-- the store a timed-out attempt met, ctx.lock_done to whether it succeeded.
-- Raises the trace line and why on a mismatch.
function M.check_attempt(S, ctx, label, me, before, t0, r, loc)
  if not r[1] then return end
  local t1 = S.now_ns
  local ok, err = r[2] == true, r[2] ~= true and r[3] or nil
  local timed_out_err = M.timed_out(loc or LOC)
  local timed_out = not ok and err == timed_out_err
  local why
  if before.kind == 'live pid' then
    if not timed_out then why = 'expected ' .. timed_out_err end
    ctx.blocker = ctx.by_pid[before.pid]
  elseif not ok then
    why = 'expected success'
  elseif t1 - t0 > M.WAIT_NS then
    why = 'succeeded after its deadline'
  end
  local line = string.format('%s lock attempt alone %s: %s%s -> %s (%.3f s)', me, label, before.kind,
    before.pid and (' ' .. before.pid) or '', ok and 'ok' or tostring(err), (t1 - t0) / 1e9)
  table.insert(S.trace, line)
  if why then error(line .. ': ' .. why, 0) end
  if ok then ctx.lock_done = true end
end

return M
