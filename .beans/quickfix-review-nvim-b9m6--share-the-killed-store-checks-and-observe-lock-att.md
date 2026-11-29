---
# quickfix-review-nvim-b9m6
title: Share the killed-store checks and observe lock attempts through one wrapper keyed by process
status: draft
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-29T20:43:28Z
updated_at: 2026-11-29T20:50:46Z
parent: quickfix-review-nvim-ywcj
---

## Review

**Refactor: move the killed-store run's call kinds and file checks into `test/sim_check.lua`, and observe lock attempts through one wrapper keyed by process.**

**For:** quickfix-review-nvim-sssq, which checks every crash with the killed-store run's kinds and checks and restarts a slot under its old name. quickfix-review-nvim-5imt and quickfix-review-nvim-mjua, whose fault kinds each need hooks on lock attempts in one run.

**Not in this bean:** restarting a slot, quickfix-review-nvim-sssq; the fault table, quickfix-review-nvim-5imt.

**Background.** `kinds_of`, `check_inflight`, `private_pid_path` and `marker_of_temp` are locals of `test/test_sim_kill.lua`, and its end-of-run file checks are written inline in `run` [E1]. Each fault property wraps `lock.with_lock` itself, or through `check.track_locked`, with an `inside`/`in_fn` guard keyed by actor name [E2]. When two such wrappers stack in one run, the outer one sets `inside[me]`, and the inner one passes the call straight through, so its checks never run. An entry set on entry is cleared only when the call returns, so it outlives a killed actor.

## The edit

### Commit 1: Share the killed-store run's call kinds and file checks

`kinds_of`, `check_inflight`, `MARKERS`, `marker_of_temp` and `private_pid_path` move unchanged into `test/sim_check.lua`. The torn-temp, temp, marker and torn-marker checks at the end of `run` become `check.check_files(S, ctx)`, which returns the coverage keys it reached (`marker_rewritten`) for `run` to add to `res.covered`. The sync comparisons and `check_inflight` stay in `run`, in the same order. `test/test_sim_kill.lua` calls the shared versions.

### Commit 2: One observer of lock attempts

`check.observe_locks(S, ctx, opts)` wraps `lock.with_lock` once and returns its undo. `observe(hooks)` adds any number of `{ before(me, loc, st), after(me, r, token) }`; `after` runs in reverse order.
- `inside`/`in_fn` are keyed by the process (the actor's table), not its name. A killed actor's entry counts as absent; a later actor under the name is a new table.
- Every reader moves to that key: `check.kinds_of`, the freeze, power and descriptor-limit runs, and the kill run's `others_inside`.
- `opts.report_overlap` turns on the report of two processes in the locked function, by actor name: on for freeze and descriptor limits, as through `track_locked` today.
- The kill, power, freeze, descriptor-limit and lock-file properties move onto it; `track_locked` and their own wrappers go.

Both commits keep every trace and error byte for byte.

## Verify

### Tests

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 2) Two hooks observed on one run both see every outermost lock attempt. An actor killed inside the locked function leaves no entry: an actor started under its name is checked on its next attempt.

### Manual

- [ ] (commits 1, 2) For seeds 1 to 50 of each fault property, the trace listing, the error and the sorted `res.covered` before and after each commit are byte for byte the same (a throwaway runner dumping them per seed, then `diff`).

### Code review

Only adopt's wrapper, which tells its two locks apart, stays in the property files: `rg -l 'lock\.with_lock = function' test/test_sim_kill.lua test/test_sim_power.lua test/test_sim_freeze.lua test/test_sim_fds.lua test/test_sim_lock_file.lua test/test_sim_adopt.lua` → prints `test/test_sim_adopt.lua`

## Do not

- Do not key the observer's state by actor name. A slot restarted under its name would inherit a dead process's `inside` entry and skip every check (quickfix-review-nvim-sssq).

---

## Evidence

### Lists

**E1.** `test/test_sim_kill.lua` defines the four helpers locally: `rg -c '^local function (kinds_of|check_inflight|private_pid_path|marker_of_temp)\b' test/test_sim_kill.lua` → prints `4`, after prints `0`

**E2.** Lock-attempt wrappers in the simulated tests, one per file:
```sh
rg -c --sort path 'lock\.with_lock = function' test/sim_check.lua test/test_sim_fds.lua test/test_sim_kill.lua test/test_sim_lock_file.lua test/test_sim_power.lua
```
```expect
test/sim_check.lua:1
test/test_sim_fds.lua:1
test/test_sim_kill.lua:1
test/test_sim_lock_file.lua:1
test/test_sim_power.lua:1
```
