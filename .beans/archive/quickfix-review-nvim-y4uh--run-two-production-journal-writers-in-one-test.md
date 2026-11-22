---
# quickfix-review-nvim-y4uh
title: Run two production journal writers in one test
status: completed
type: feature
priority: normal
created_at: 2026-11-18T17:40:07Z
updated_at: 2026-11-22T16:45:19Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-wpiv
    - quickfix-review-nvim-y8pj
    - quickfix-review-nvim-4g2z
---

## Review

**Decision: Simulate two Neovims writing to one review at once, in a test that replays exactly from the seed number the failing test prints.**

- A change to how the plugin's tests work: you see no change.
- Each simulated Neovim adds comments, takes the plugin's real lock and picks up the other's comments exactly as it does in real use.
- The test can make one Neovim wait while the other saves, and can make a comment you add land just as the plugin starts a new file for the review.

| Situation | What you'll see |
|---|---|
| Both Neovims add comments when the review has grown large enough that the plugin is about to start a new file for it | After each Neovim reloads the other's comments, its list shows every comment that was added, each exactly once. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** loading comments through a fake filesystem, quickfix-review-nvim-xqhy; saving and the lock's files through it, quickfix-review-nvim-y8pj; per-store clock, wait, entropy, process identity and lock ownership, quickfix-review-nvim-4g2z; the simulated filesystem and seeded scheduler, quickfix-review-nvim-wpiv; moving the other generated concurrency tests into the simulator, quickfix-review-nvim-4dx6; simulated process death (quickfix-review-nvim-jd7b). The real child-process lock tests remain [E3].

**My choices, unconfirmed:** the simulated two-Neovim test lives in `test/test_sim_writer.lua`.

## The edit

### Commit 1: Pin the two-writer behavior on disk

Extend the two-process sealing test [E1]: draw each writer's add bodies from a seed, keeping the writer-name prefix and the body length, so the run still seals. Each writer prints the bodies of its successful adds instead of requiring all 50. After both exit, the test sets up `storage_file` on that file and compares the comments a fresh sync lists against the printed adds. Keep the existing real-filesystem checks.

### Commit 2: Emulate flock and the mkdir lock in the simulated fs

wpiv's fs gains directories and the `flock`, `mkdir` and `rmdir` calls quickfix-review-nvim-y8pj gave the fs, each yielding as its other calls do.

- `flock`: one exclusive lock per simulated file, owned by an open file description; `LOCK_EX|LOCK_NB` from another description fails with the errno `lock.lua` reads as contention [E2]; `LOCK_UN`, or closing the description, releases it [E4].
- `mkdir` of an existing path fails `EEXIST`, which `lock.lua` reads as busy [E2]; `rmdir` removes only an empty directory; `rename` moves a directory with its entries.

### Commit 3: Exercise two production writers in the simulator

Run two stores against one review on wpiv's filesystem and scheduler, sharing that fs. Each store's wait yields to the scheduler and advances the simulated clock. Seeded adds and syncs on each store, with a low `segment_max_bytes`; each run confirms contention (a store's flock failed and it took the lock later) and a seal (at least two segments).

## Verify

### Tests

```sh
scripts/test.sh test/test_sealing.lua test/test_sim_lock.lua test/test_sim_writer.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) Two real Neovims add across a seal → a fresh sync lists each successful add once.
- [ ] (commit 2) Seeded sequences of open, `LOCK_EX|LOCK_NB`, `LOCK_UN` and close on up to three descriptions of one file, plus `mkdir`, `rmdir` and `rename` of a lock directory holding a pid file, run on disk through `file.disk` in this process and on the simulated fs → the same result and errno at every step.
- [ ] (commit 3) Seeded two-store schedules with contention and a seal → both stores list exactly the successful adds, event IDs unique; a run with no contention or no seal fails.

### Manual

- [ ] Temporarily let the simulated `flock` succeed on a file another description holds. The commit 2 test fails at that step, and the commit 3 test fails. Restore it.

### Code review

- Both stores, their locks included, are given the one shared fs.
- The simulated wait yields through the scheduler and never sleeps.

## Do not

- Do not return from the simulated wait without yielding: the waiter runs to its deadline while the holder never moves, every contended add times out, and the test still passes on the adds that succeeded.

---

## Evidence

### Code

**E1.** `test/test_sealing.lua` "two Neovims appending while sealing lose and duplicate nothing" runs two headless Neovims of 50 adds each with `segment_max_bytes = 3000`, requires every add to succeed, and checks the events on disk, not what a sync lists.

**E2.** `lua/quickfix-review/store/lock.lua` `with_flock` retries a failed flock only on `EAGAIN` and `EINTR`, and treats any other errno as unsupported; `take` reads `EEXIST` from `uv.fs_mkdir` as busy.

### Lists

**E3.** `test/test_lock.lua` has exactly three tests of a holder that died: killed with kill -9, or leaving a mkdir lock with a dead pid.
```sh
grep -cE "killed with kill -9|with a dead pid" test/test_lock.lua
```
→ prints `3`

### Outside

**E4.** flock(2): a lock belongs to an open file description; separate `open` calls, even in one process, give descriptions locked independently; `LOCK_UN` or closing every fd of the description releases it. man-pages 6.20, checked 2026-11-19.
