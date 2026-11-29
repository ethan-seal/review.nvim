---
# quickfix-review-nvim-6ain
title: Fail file opens with EMFILE or ENFILE in a seeded run
status: completed
type: task
priority: normal
created_at: 2026-11-29T15:59:05Z
updated_at: 2026-11-29T18:55:31Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-w7n0
    - quickfix-review-nvim-4d5a
    - quickfix-review-nvim-cw9s
---

## Review

**Decision: Make a test Neovim's file opens fail as if it hit its open-file limit, then check no comment is lost.**

- Running out of open files: a Neovim at its limit (`EMFILE`), or the machine at its own (`ENFILE`), fails every open until the limit lifts.
- Tests only: you see no change in use.
- A failed open may refuse or time out an add, but never loses or invents a comment, or lets a lock file it could not read make a Neovim take over the lock of one still running.

| Situation | What you'll see |
|---|---|
| An open-file-limit test finds a lost or invented comment, two Neovims writing at once, or a running Neovim's lock broken | `fd exhaustion: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the failed opens among them, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** disk errors (`EIO`, `ENOSPC`), not planned; a power cut or a kill during exhaustion, `test_sim_power.lua` and `test_sim_kill.lua`; adopt's opens, `test_sim_adopt.lua`. A failed read of its own lock pid file at release or read-back leaves the lock naming a running Neovim today [E3]: quickfix-review-nvim-cw9s retries it and reports the error, which the property expects.

**My choices, unconfirmed:** the property is `fd exhaustion`, in `test/test_sim_fds.lua`; limits of 0 to 2 held descriptors per Neovim, lasting up to 3 s (past the lock's 1 s wait).

**Background**: every file of the review's store is opened through one `fs.open` of the store's fs [E10]; the simulator's never fails except for a directory, an existing path opened `wx` or a missing path [E1]. A failed open reaches a different caller with a different outcome [E2][E4][E5][E6]. quickfix-review-nvim-w7n0 makes an unreadable lock pid file count as held; quickfix-review-nvim-4d5a edits `sim_fs.lua` first, in dl1m's order.

## The edit

### Commit 1: Share the seeded runs' trace listing, call path and lock tracking in sim_check

`sim_check.lua` gains `listing(trace)`, `path_of(S, call)` and `seg_tmp(pid)`, which the simulated test files each define alike today [E11][E12][E13], and `track_locked(S, ctx, after)`, the wrapper on `lock.with_lock` that `test_sim_freeze.lua` uses to set `ctx.inside` and `ctx.in_fn` and to flag two stores in the locked function [E9]; `after(me, r)`, called after each outermost call, keeps freeze's peer-timeout coverage. Each test file calls the shared ones. No trace or error changes.

### Commit 2: Fail opens at a descriptor limit in the simulator

`S.limit_fds(limit, ms, victim)`: for `ms` of the monotonic clock, an open by the actor `victim` fails `EMFILE` while it holds `limit` or more descriptors (directories included); with no victim, an open by any actor fails `ENFILE` while all actors together hold that many. The limit is checked before the path, as on Linux [E14]. A failed open parks and traces as any call, returns nil, `<code>: <path>`, the code, and changes nothing (Rule L1); only opens fail, so close, flock and every call on a held descriptor still work (Rule L2). Each failed open is recorded with its actor, path, flags and code. A power cut clears the limit. The rules are stated at `S.limit_fds` and the header model updated. By-example tests in new `test/test_sim_fds.lua`, listed in `test/run.lua`.

### Commit 3: Check the review across exhaustion

`fd exhaustion`, in `test_sim_fds.lua`, in `test_sim_kill.lua`'s style [E8] and with the shared helpers: two stores with seeded adds, syncs and snapshot puts, `segment_max_bytes` low, no kills; some runs start with a leftover lock: a dead Neovim's, one naming a live pid that has no store and leaves the process table at a seeded time, or an empty folder. At a seeded call of a seeded kind of open, a seeded limit starts. The kinds are the opens the plugin makes, told apart by path and flags [E10]: flock file, lock pid read, lock pid write, marker temp, segment append, segment temp, segment read, snapshot (a get's read, a put's of an existing one), snapshot temp, folder fsync. The files are checked against the adds `store.add` acknowledged [E7]. A spy on `vim.notify` records the messages.

## Why it holds

**The property**: after every limit lifts, the files hold exactly the acknowledged adds, no lock of a running Neovim was broken meanwhile, and none is left naming a store without the error of quickfix-review-nvim-cw9s.

- **Failed opens change nothing.** Rule L1: a failed open leaves no file, stamp or descriptor of its own [E14].
- **Unreadable is held.** An attempt on a leftover lock with a whole pid file, whose pid read failed, leaves the folder as it was unless a read of its own succeeded; a lock naming a running store other than the attempter is never moved or removed (quickfix-review-nvim-w7n0).
- **Refused is unwritten.** An add that returns false wrote no comment: it fails at the markers, the lock, the sync under it, the first segment or the append, each before its one write [E6].

**Not covered:** a failed open the plugin ignores by design (the folder fsync, a failed seal); a failed folder listing, which fails `EMFILE` on Linux too and reads as no segments; the comments shown after a failed reload, empty until the next sync.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_fds.lua test/test_sim_kill.lua test/test_sim_freeze.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 2) A victim at limit 0: its create-open fails `EMFILE`, no file is made, no stamp or clock moves; at limit 1 holding one descriptor, its second open fails, a read on the first works, and after a close an open succeeds; with no victim, `ENFILE` fails another actor's open; after `ms` the opens succeed.
- [ ] (commit 3) Over the default seeds: never two stores in the locked function; at every pick each store inside it has its lock folder naming it; after the limits lift and a final sync each store's comments equal `gen.oracle` of the final segments, which hold exactly the acknowledged adds; no `<lock>.<hex>.tmp.<pid>` folder remains.
- [ ] (commit 3) An attempt on a leftover lock with a whole pid file, a pid read of it failed → it ends `Timed out waiting for the lock <loc.lock>` or `Could not lock <loc.lock>: …`, or succeeds only after a read of its own that worked, otherwise leaving the folder's inode and pid bytes as they were; one naming a running store other than the attempter always ends refused or timed out, unchanged.
- [ ] (commit 3) A `snapshots.get` met by a failed open returns nil or the saved lines, warns of no corruption, and returns the lines once the limit lifts (the property checks these itself; `check_gets` runs after); every sha `snapshots.put` returned has its file.
- [ ] (commit 3) After every outermost `with_lock` call, a lock folder naming that store means the error of quickfix-review-nvim-cw9s was reported: returned if it came before the function, notified if after.
- [ ] (commit 3) Coverage over the default seeds: a failed open of each kind, a pid read failed in an attempt on a leftover lock, that error reached, an `ENFILE`; one seed run twice gives the same trace; a forced failure reports `QFR_SEED=<n>` and lists the failed opens.

### Manual

- [ ] (commit 1) Print seed 1's trace of each of the eight properties before and after the move: the listings are equal.
- [ ] (commit 3) Make `read_pid` return missing on a failed read: the leftover-lock check fails.

## Do not

- Do not fail a close, flock or a call on a held descriptor: `EMFILE` never does, and a store could not free what it holds (Rule L2).
- Do not leave a failed open's side effect, a created file or a stamp: `fs.open` makes the file before it returns, so a check placed after that point fails silently (Rule L1).
- Do not call `check_gets` while a limit holds: it raises when `snapshots.get` returns nil.

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `fs.open` fails only `EISDIR`, `EEXIST` or `ENOENT`, and makes or truncates the file before it returns a descriptor.

**E2.** `lua/review/store/lock.lua` `with_flock` returns false and `Could not lock <path>` when the flock file's open fails, without a fallback; `read_pid` gives nil for a failed read.

**E3.** `lua/review/store/lock.lua` `release` removes the lock only when `read_pid` gives the store's own pid, and `take` returns `'lost'` when its read-back does not.

**E4.** `lua/review/log.lua` `append` and `lua/review/storage.lua` `atomic_write` return false and the error when their open fails, writing nothing; `segment.lua` `create` returns nil and the error; `segment.fsync_dir` ignores a failed open.

**E5.** `lua/review/store/reader.lua` answers a failed segment read with `nil` and the error, or `'stale'`; `sync_data` reloads on `'stale'`; `lua/review/snapshots.lua` `get` returns nil for a failed read, without warning or caching.

**E6.** `journal.lua` `locked` returns false when its folder, markers or the lock fail; `sync.lua` `mutate_at` refuses the add when the sync under the lock fails, the first segment cannot be made or the append lands nothing, and returns the result when only the read-back fails.

**E7.** `test/sim_check.lua` `add` acknowledges an add only when `store.add` succeeds; `check_acked` checks every acknowledged body is in the files; `check_gets` raises when `snapshots.get` returns nil.

**E8.** `test_sim_kill.lua` and `test_sim_freeze.lua` run seeded runs with `TARGETS` and `COVERAGE` lists, and a forced-failure test of the seed report.

**E9.** `test_sim_freeze.lua` wraps `lock.with_lock` to set `ctx.inside` and `ctx.in_fn`, flag two stores in the locked function and count a peer's timeout.

### Lists

**E10.** Exactly seven files open files through an fs.
```sh
rg -l 'fs\.open\(' lua/review | sort
```
```expect
lua/review/file.lua
lua/review/log.lua
lua/review/snapshots.lua
lua/review/storage.lua
lua/review/store/adopt.lua
lua/review/store/lock.lua
lua/review/store/segment.lua
```

**E11.** Eight simulated test files define `listing(trace)`: `rg -l '^local function listing\(trace\)' test | wc -l` → prints `8`, after prints `0`

**E12.** Three define `path_of(S, call)`: `rg -l '^local function path_of\(S, call\)' test | wc -l` → prints `3`, after prints `0`

**E13.** Two define `seg_tmp(pid)`: `rg -l '^local function seg_tmp\(pid\)' test | wc -l` → prints `2`, after prints `0`

### Outside

**E14.** Linux open(2) (man-pages): `EMFILE` is the per-process limit, `ENFILE` the system-wide one; checked on Linux 6.18 on 2026-11-29 under `RLIMIT_NOFILE` 4: the open after the limit, with `O_CREAT`, fails `EMFILE` and creates no file.
