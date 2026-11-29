---
# quickfix-review-nvim-w7n0
title: Break a mkdir lock whose pid file has no final newline
status: draft
type: bug
created_at: 2026-11-29T14:57:20Z
updated_at: 2026-11-29T14:57:20Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-bccp
---

## Review

**Symptom**: After a Neovim is killed while taking a review's lock, every add can fail with `review: Timed out waiting for the lock <path>` until the lock folder is deleted.

**Decision: A review's lock left behind by a Neovim killed while taking it is cleared once it was taken more than 10 s before or after now.**
- Torn write: today such a lock can look as if another running program holds it (`1`, init, among them), so it is never cleared.
- Nothing else changes: a lock held by a running Neovim is still never cleared.

| Situation | What you'll see |
|---|---|
| A Neovim was killed while taking a review's lock more than 10 s ago | The next add succeeds. |
| A Neovim was killed while taking a review's lock under 10 s ago | As today: `review: Timed out waiting for the lock <path>`, until 10 s have passed. |

**Breaks or can't be undone:** nothing.

**My choices, unconfirmed:** the same 10 s already used for a lock left by a Neovim killed before it wrote anything.

**Root cause**:
1. `take` writes `<pid>\n` in one write; the kernel can commit a prefix and the writer then die of a SIGKILL (quickfix-review-nvim-bccp, Answer), and a short count with the folder still there leaves the prefix too, `take`'s `rmdir` failing on the non-empty folder [E1].
2. `read_pid` returns the digits before the first `\n`, so a prefix reads as a smaller pid [E2].
3. `stale` breaks a lock with a pid only when that pid is dead or its own, and `pid_alive` counts a pid owned by another user, such as 1, as alive [E3]; while a process with the prefix pid lives, each attempt waits its 1 s and times out [E4].

**Reproduction**: in `test/test_lock.lua`, make the lock folder, write `1` with no newline to its pid file, then set the folder's mtime 20 s back with `uv.fs_utime` (creating the pid file moves it [E7]); `lock.with_lock` returns false and `Timed out waiting for the lock <loc.lock>`.

**Expected**: the function runs and the lock folder is gone.

## The edit

### Commit 1: Judge a stale lock again before moving it aside

`break_lock`'s check before its rename becomes `stale` run again on the folder now at the lock's path: it moves the folder only when that judges it stale by the same pid as before, or by age again when it was judged by age [E3]. A folder gone or replaced by a fresh one since is left alone. The comment above `break_lock` says the verdict is re-made on the current folder.

### Commit 2: Read a lock's pid file without its final newline as no pid

`read_pid` is the single judge of whether a pid file is whole: it returns a pid only for data matching `^(%d+)\n`, and nil for anything else (empty, a digit prefix, digits without the newline). `stale`, `break_lock`, `release` and `take` all read through it and stay as they are, so `stale`'s age rule [E3] judges a torn file.

`test/sim_check.lua` `lock_state`, whose kind `check_attempt` judges each simulated lock attempt by [E6], reads the pid by the same rule [E5]; its comment, and `check_attempt`'s, stop calling a torn file a live store's. The simulated tests' choice of a live store to put on a torn pid (`test_sim_kill.lua`, `test_sim_power.lua`) keeps reading the leading digits: that is the case being fixed.

## Why it holds

**The property**: a lock is never broken while the Neovim that took it is running.

- **Whole once held.** `take` returns `'ok'` only after a write of the whole line and reading back its own pid [E1], so a running holder's file always ends in `\n`.
- **Fresh until written.** Between `take`'s mkdir and its write the file reads as no pid, as today; the folder's mtime, set by the mkdir and moved by the pid file's creation [E7], keeps it within 10 s of now [E3].
- **Judged on the folder it moves.** `break_lock` re-judges the folder at the path just before its rename (commit 1), so an age verdict on a torn folder never moves its replacement, outside the window between that check and the rename that a pid verdict has today.

**Not covered**, as today: the folder's mtime and the reader's clock more than 10 s apart while a holder is before its pid write (a clock step, a file server's clock); a whole pid file the reader cannot read (`EMFILE`, `EIO`), judged by age.

## Verify

### Tests

`scripts/test.sh test/test_lock.lua test/test_sim_lock.lua test/test_sim_kill.lua test/test_sim_power.lua` → exit 0

`scripts/test.sh` → exit 0

- [ ] (commit 1) A lock with no pid judged stale by age, replaced by a fresh folder before `break_lock` re-reads it → the fresh folder is left in place and nothing is moved aside.
- [ ] (commit 2) A lock folder whose pid file holds `1` with no newline, the folder's mtime 20 s back → `with_lock` runs its function and the folder is gone.
- [ ] (commit 2) The same, the folder's mtime 5 s back → `with_lock` returns `Timed out waiting for the lock <loc.lock>`.
- [ ] (commit 2) The simulated kill and power-cut tests pass over the default seeds with no coverage key dropped, `pid_write_live` included; keys a torn file can no longer reach (a live or own pid, a blocker store) are aimed at whole pid files instead, per dl1m's shared hazards.

### Manual

- [ ] Restore `read_pid`'s old rule with the rest of commit 2 in place: the 20 s test times out, and `test_sim_kill.lua` fails on a torn pid file naming a live store.

### Code review

- Each rule of Why it holds holds in the finished code.

## Other steps

- [ ] (commit 2) The property and its three rules in the comment above `read_pid`.
- [ ] (commit 2) `docs/journal.md`, Locking: name the torn pid file next to the reused-pid trade-off, cleared after `STALE_SECONDS`.

## Do not

- Do not unlink the pid file in `take`'s short-write path so its `rmdir` succeeds: after a breaker moved the folder away, the folder at that name may be another taker's, and its pid file would go.

---

## Evidence

### Code

**E1.** `lua/review/store/lock.lua` `take` writes `tostring(pid) .. '\n'` with one `fs.write` at offset 0. When the open fails or the count is short and the folder is still there, it calls `fs.rmdir` on it, the pid file still inside, and returns an error; it returns `'ok'` only when the write was whole and `read_pid` then gives its own pid.

**E2.** `lua/review/store/lock.lua` `read_pid` takes the part before the first newline: `grep -cF "snap.data:match('^[^\n]*')" lua/review/store/lock.lua` → prints `1`, after prints `0`

**E3.** `lua/review/store/lock.lua` `stale` breaks a lock with a pid only when it is this process's or the store's `pid_alive` is false, and one with no pid when the folder's mtime is more than `STALE_SECONDS` (10) from the store's `time()`, returning the pid it judged by or nil; `break_lock` today only re-reads the pid and compares it with that. The default `pid_alive` (`lua/review/store/state.lua`) is `log.pid_alive`, which counts every `kill(pid, 0)` error but `ESRCH`, `EPERM` included, as alive.

**E4.** `lua/review/store/lock.lua` `with_mkdir` retries a lock that is not stale for `WAIT_MS` (1000), then returns `Timed out waiting for the lock <path>`.

**E5.** `test/sim_check.lua` `lock_state` reads the pid as the file's leading digits: `grep -cF "data:match('^%d+')" test/sim_check.lua` → prints `1`, after prints `0`

**E6.** `test/sim_check.lua` `check_attempt` expects a timeout for `lock_state`'s kind `'live pid'`, and the age rule for `'no pid'`.

### Outside

**E7.** POSIX `open()` (Issue 8, pubs.opengroup.org, read 2026-11-29): with `O_CREAT` and a file that did not exist, a successful open marks the parent directory's last data modification and status change timestamps for update.
