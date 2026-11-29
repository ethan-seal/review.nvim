---
# quickfix-review-nvim-dl1m
title: Simulate clock jumps, freezes and power cuts in the crash tests
status: completed
type: epic
priority: normal
created_at: 2026-11-22T22:14:34Z
updated_at: 2026-11-29T18:55:31Z
---

## Review

**Decision: Grow the crash tests from kills to clock jumps, frozen processes and power cuts, with the review kept in the repo, the default.**
- The other ways a real machine misbehaves, not only a killed Neovim.

- Deterministic simulation testing: repeatable runs of the plugin's own save and load code against a fake disk, each replayable with `QFR_SEED=<n>`.
- Tests only, except where a run finds a real fault: the two bugs below were found while planning it and are fixed first.
- Follows quickfix-review-nvim-lmmg, which built the fake disk and the tests where two Neovims save to one review at once, or one is killed mid-save.

**Breaks or can't be undone:** nothing.

**Not in this epic:** crashes while saving a snapshot (the copy of a commented file) or running `qfr.lua adopt`, which first need those parts to save to the same fake disk the tests use, quickfix-review-nvim-r0oe; a disk that reports data saved before it is, not planned.

**My choices, unconfirmed:** none beyond each bean's own.

## Background

`test/sim_fs.lua` is a seeded simulated filesystem and scheduler: production stores run as coroutines on it, yielding at each fs call, and `S.kill` ends one where it is parked (quickfix-review-nvim-jd7b). Its properties are `test/test_sim_writer.lua`, `test/test_sim_journal.lua`, `test/test_sim_kill.lua`, `test/test_sim_reader.lua` and `test/test_sim_lock.lua`.

## Subtasks, in order

| Bean | What | Blast radius | Workable now |
|---|---|---|---|
| quickfix-review-nvim-fy4w | Run the simulated tests with the review kept in the repo | tests | yes |
| quickfix-review-nvim-6ttv | Make the tests' waits use fake time so they run fast | tests | yes |
| quickfix-review-nvim-kjcc (bug) | Stop adding a comment from timing out after a Neovim crashed while saving a comment and the clock was then set back | every comment added after a crash and a clock set back | yes |
| quickfix-review-nvim-7crw (bug) | Keep a new project's first review after a power cut | the first comment added in a new project | yes |
| quickfix-review-nvim-bccp (finding) | Whether a crash or a full disk while a comment is being saved can make adding any later comment time out until the lock folder is deleted: yes, on Linux | every comment added after such a crash | answered |
| quickfix-review-nvim-w7n0 (bug) | Put a review's lock in place only with its pid inside, so a crashed Neovim's lock clears at once | every comment added after such a crash | yes |
| quickfix-review-nvim-ypnq | Let the tests set the clock forward or back | tests | after 6ttv, kjcc |
| quickfix-review-nvim-8dkr | Freeze a simulated Neovim or suspend the machine | tests | after 6ttv, ypnq |
| quickfix-review-nvim-djkn | Cut the power at any step of a test run, each replayable with `QFR_SEED` | tests | after 6ttv, ypnq, fy4w, 7crw |
| quickfix-review-nvim-4d5a (bug) | Refuse to lock a review while a file sits at its lock path | every change while such a file exists | after w7n0 |
| quickfix-review-nvim-cw9s (bug) | Retry, then report, a lock pid file a Neovim cannot read of its own lock | every comment other Neovims add while it is held | after w7n0 |
| quickfix-review-nvim-6ain | Fail file opens with EMFILE or ENFILE in a seeded run | tests | after w7n0, 4d5a, cw9s |

## Shared hazards

- `test/sim_fs.lua` is edited by every simulator bean: each lands on the tree the previous one left, in the order above, and updates the header comment's model of time, processes and disk with it.
- Coverage lists (`test_sim_kill.lua`'s `COVERAGE` and its successors) must keep passing over the default seeds; retune how runs aim their faults, never shorten a list.

## Acceptance for the whole arc

- Every bean above completed.
- `scripts/test.sh` → exit 0, with the freeze and power-loss properties among the simulated tests.
