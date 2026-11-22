---
# quickfix-review-nvim-dl1m
title: Simulate clock jumps, freezes and power cuts in the crash tests
status: todo
type: epic
created_at: 2026-11-22T22:14:34Z
updated_at: 2026-11-22T22:14:34Z
---

## Review

**Decision: Grow the crash tests from kills to the other ways a real machine misbehaves: clock jumps, frozen processes and power cuts, on the default layout.**

- Deterministic simulation testing: seeded runs of the plugin's own store code on a fake disk, each replayable with `QFR_SEED=<n>`.
- Tests only, except where a run finds a real fault: the two bugs below were found while planning it and are fixed first.
- Follows quickfix-review-nvim-lmmg, which built the simulator, two writers, the journal properties and kills.

**Breaks or can't be undone:** nothing.

**Not in this epic:** crashes during snapshot writes and `qfr.lua adopt`, which need those parts on the shared path to disk first, quickfix-review-nvim-r0oe; a disk that lies about flushes, not planned.

**My choices, unconfirmed:** none beyond each bean's own.

## Background

`test/sim_fs.lua` is a seeded simulated filesystem and scheduler: production stores run as coroutines on it, yielding at each fs call, and `S.kill` ends one where it is parked (quickfix-review-nvim-jd7b). Its properties are `test/test_sim_writer.lua`, `test/test_sim_journal.lua`, `test/test_sim_kill.lua`, `test/test_sim_reader.lua` and `test/test_sim_lock.lua`.

## Subtasks, in order

| Bean | What | Blast radius | Workable now |
|---|---|---|---|
| quickfix-review-nvim-fy4w | Run the simulated tests on the in-repo layout | tests | yes |
| quickfix-review-nvim-6ttv | Wait on the simulated clock and skip idle time | tests | yes |
| quickfix-review-nvim-kjcc (bug) | Break a pid-less lock whose time lies ahead of the clock | every add after a crash and a clock set back | yes |
| quickfix-review-nvim-7crw (bug) | Flush a new review's directories into their parents | the first add in a new project | yes |
| quickfix-review-nvim-ypnq | Step the simulated wall clock | tests | after 6ttv, kjcc |
| quickfix-review-nvim-8dkr | Freeze a simulated Neovim or suspend the machine | tests | after 6ttv, ypnq |
| quickfix-review-nvim-djkn | Cut the power at any step of a seeded run | tests | after 6ttv, ypnq, fy4w, 7crw |

## Shared hazards

- `test/sim_fs.lua` is edited by every simulator bean: each lands on the tree the previous one left, in the order above, and updates the header comment's model of time, processes and disk with it.
- A seed that breaks a property on today's code is a plugin fault until shown otherwise: stop the bean as blocked with the seed and the steps, and file the fix first, as kjcc and 7crw were.
- Coverage lists (`test_sim_kill.lua`'s `COVERAGE` and its successors) must keep passing over the default seeds; retune how runs aim their faults, never shorten a list.

## Acceptance for the whole arc

- Every bean above completed.
- `scripts/test.sh` → exit 0, with the freeze and power-loss properties among the simulated tests.
