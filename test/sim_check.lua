-- Checks of a simulated review (test/sim_fs.lua) after a Neovim is gone, shared
-- by the tests that end one (test_sim_kill.lua, test_sim_power.lua): the
-- comments its files hold, what a lock attempt meets, and how it must end.
-- Each takes the simulation `S`, and what the caller keeps: its context, the
-- trace label.
local M = {}

local root = vim.env.QFR_TEST_ROOT
local gen = dofile(root .. '/test/gen_journal.lua')
local sim_fs = dofile(root .. '/test/sim_fs.lua')
local segment = require('review.store.segment')

local LOC = sim_fs.LOC
local PID_FILE = LOC.lock .. '/pid'

-- store/lock.lua's STALE_SECONDS and WAIT_MS: today's behaviour, which the
-- lock checks expect
M.STALE_SECONDS, M.WAIT_NS = 10, 1000 * 1e6
M.TIMED_OUT = 'Timed out waiting for the lock ' .. LOC.lock

-- The bytes of the file at `path` in `S`, or nil
function M.data_of(S, path)
  local ino = S.paths[path]
  return ino and S.files[ino].data
end

-- The comments gen.oracle folds from the simulated journal's segments, as
-- they are now (written to a scratch dir)
function M.oracle(S)
  local dir = vim.fn.tempname() .. '-oracle'
  vim.fn.mkdir(dir, 'p')
  for _, n in ipairs(segment.list(LOC.events, S.fs)) do
    local fh = io.open(segment.path(dir, n), 'wb')
    fh:write(M.data_of(S, segment.path(LOC.events, n)))
    fh:close()
  end
  local got = gen.oracle(dir)
  vim.fn.delete(dir, 'rf')
  return got
end

-- Add a note on the file `abs` as the actor `name`, with `body`, tracing it:
-- the body of one that returned success is pushed onto ctx.acked
function M.add(S, ctx, abs, name, body)
  table.insert(S.trace, name .. ' add ' .. body)
  if require('review.store').add({ filename = abs, lnum = 1, kind = 'note', body = body }) then
    table.insert(ctx.acked, body)
    table.insert(S.trace, name .. ' added ' .. body)
  end
end

-- Raise unless every body in ctx.acked (the adds that returned success) is
-- among the comments the simulated journal's files hold (oracle's).
-- Returns: the oracle's comments
function M.check_acked(S, ctx)
  local want_list = M.oracle(S)
  local bodies = {}
  for _, c in ipairs(want_list) do bodies[c.body] = true end
  for _, body in ipairs(ctx.acked) do
    if not bodies[body] then
      error('the add of "' .. body .. '" returned success, but the files do not hold it', 0)
    end
  end
  return want_list
end

-- What a taker `st` meets: no lock directory, or one naming no pid (a
-- missing or empty pid file, or one torn before any digit), the taker's
-- pid, a live store's or a dead one (its leading digits)
function M.lock_state(S, st)
  local d = S.dirs[LOC.lock]
  if not d then return { kind = 'free' } end
  local data = M.data_of(S, PID_FILE)
  local p = data and tonumber(data:match('^%d+'))
  if not p then return { kind = 'no pid', mtime = d.mtime.sec } end
  if p == st.services.pid() then return { kind = 'own pid', pid = p } end
  return { kind = S.alive[p] and 'live pid' or 'dead pid', pid = p }
end

-- A no-pid lock's age in the wall clock now: the one reader's seconds
-- less the directory's mtime
local function lock_age(S, before) return (S.wall()) - before.mtime end

-- Record that lock's age from now to the call of the returned function:
-- now, at every scheduler pick, either side of every clock step (a step
-- inside the attempt sets covered.step_in_attempt). Returns the ages
-- (appended to as the run goes) and the function, which records the last
-- one and stops watching.
function M.watch_ages(S, before, covered)
  local ages = { lock_age(S, before) }
  local on_step, step = S.on_step, S.step
  local function note() table.insert(ages, lock_age(S, before)) end
  S.on_step = function()
    note()
    if on_step then on_step() end
  end
  S.step = function(ms)
    covered.step_in_attempt = true
    note()
    step(ms)
    note()
  end
  return ages, function()
    note()
    S.on_step, S.step = on_step, step
  end
end

-- A lock attempt made alone by `me` after `label` (e.g. 'the kill'), against
-- today's behaviour (store/lock.lua stale, docs/journal.md): it succeeds
-- within its deadline, but times out on a lock naming a live store other
-- than the taker (a reused pid, or a torn pid file naming one), and on one
-- naming no pid while its age is within STALE_SECONDS either way at every
-- pick of the attempt, a step inside it included. It succeeds on one whose
-- age is beyond at every pick, and either happens otherwise: a step out and
-- back between two of the store's age checks goes unseen (Rule C2,
-- test/sim_fs.lua).
-- `before` is lock_state's, `t0` the monotonic time at the attempt's start,
-- `r` the packed results of the attempt (pcall's first), `ages` those of
-- watch_ages. ctx.by_pid (store names by pid) is read; ctx.blocker is set to
-- the store a timed-out attempt met, ctx.lock_done to whether it succeeded.
-- Raises the trace line and why on a mismatch.
function M.check_attempt(S, ctx, label, me, before, t0, r, ages)
  if not r[1] then return end
  local t1 = S.now_ns
  local ok, err = r[2] == true, r[2] ~= true and r[3] or nil
  local timed_out = not ok and err == M.TIMED_OUT
  local why
  if before.kind == 'live pid' then
    if not timed_out then why = 'expected ' .. M.TIMED_OUT end
    ctx.blocker = ctx.by_pid[before.pid]
  elseif before.kind == 'no pid' then
    local within, beyond = true, true
    for _, age in ipairs(ages) do
      if math.abs(age) <= M.STALE_SECONDS then beyond = false else within = false end
    end
    if within then
      if not timed_out then
        why = 'expected ' .. M.TIMED_OUT .. ', the directory within ' .. M.STALE_SECONDS .. ' s of now throughout'
      elseif t1 - t0 <= M.WAIT_NS then
        why = 'timed out before its deadline'
      end
    elseif beyond and not ok then
      why = 'expected success, the directory more than ' .. M.STALE_SECONDS .. ' s from now throughout'
    elseif not ok and not timed_out then
      why = 'expected success or ' .. M.TIMED_OUT
    end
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
