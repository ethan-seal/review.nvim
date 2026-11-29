---
# quickfix-review-nvim-w7n0
title: Publish a review's mkdir lock with its pid already inside
status: completed
type: bug
priority: normal
created_at: 2026-11-29T14:57:20Z
updated_at: 2026-11-29T18:03:44Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-bccp
---

## Review

**Symptom**: After a Neovim is killed while taking a review's lock, every add can fail with `review: Timed out waiting for the lock <path>` until the lock folder is deleted.

**Decision: A review's lock is in place only once it records which Neovim holds it, so a lock that records none is cleared at once.**
- Prepared under a temporary name, then put in place in one step.
- A lock left by a crash or power cut clears on the next add, whatever the clock; no 10 s grace period.
- A running Neovim's lock is still never cleared.

| Situation | What you'll see |
|---|---|
| A Neovim was killed, or the power cut, around a review's lock | The next add succeeds. |
| A Neovim was killed while starting an add | A folder `<lock>.<8 hex>.tmp.<pid>` beside the lock, deleted by a Neovim started an hour after that one exited. |
| Another running Neovim holds the lock, or the lock folder can't be read (e.g. `sudo nvim`'s) | `review: Timed out waiting for the lock <path>` after 1 s; an unreadable one is no longer cleared after 10 s. |

**Breaks or can't be undone:** without flock, an older version's lock caught between its folder and its pid can be cleared, letting two Neovims write: restart every Neovim after updating.

**Not in this bean:** a pid reused after a reboot; not planned.

**My choices, unconfirmed:** none.

**Background**: `take` makes the lock folder, then writes `<pid>\n` into it [E1]. `stale` judges a lock with a pid by that pid's liveness, and one without by the folder's mtime against the wall clock, 10 s either way [E2].

**Root cause**:

1. A SIGKILL during `take`'s one write can leave a prefix of the pid line (quickfix-review-nvim-bccp).
2. `read_pid` reads the digits before the first newline, so a prefix reads as a smaller pid [E8].
3. `pid_alive` counts another user's pid, such as 1, as alive, so `stale` keeps the lock [E2][E3] and each attempt times out [E4].

**Reproduction**: in `test_lock.lua`, a lock folder whose pid file holds `1` with no newline: `lock.with_lock` returns false, `Timed out waiting for the lock <loc.lock>`.

**Expected**: the function runs and the lock folder is gone.

## The edit

### Commit 1: Publish the mkdir lock by renaming a filled folder into place

`take` becomes a publish: it makes a private folder beside the lock, mode 0700, named `<lock>.<8 hex>.tmp.<pid>`, writes `<pid>\n` to its `pid` file, and renames it onto the lock path [E12].
- A failed rename is `'busy'` while a folder is at the lock path, else `'lost'`: Windows cannot rename onto a folder and its error for that is unverified [E13]. The read-back of its own pid stays.
- Every outcome but a publish removes the private folder; a failed open or short write never renames.
- `break_lock` names its aside folder the same way [E11].
- The age rule stays until commit 2.

### Commit 2: Judge a lock without a whole pid stale at once

`read_pid` is the single judge of a pid file: a pid for data matching `^(%d+)\n`; missing for an error named `ENOENT`; torn for any other data; unreadable for any other failure, an unnamed one included [E5].
- `stale`: missing or torn is stale, unreadable is not, a pid as today; `STALE_SECONDS` and the age rule go [E9].
- `break_lock` re-reads: missing → `rmdir` of the lock path, never a rename; the same pid, or torn again → rename aside; else nothing.
- `test/sim_check.lua` `lock_state` reads by the same rule [E10]; `check_attempt` expects success within the deadline on 'no pid'; the lock ages it records, and `test/sim_fs.lua`'s rules on the lock folder's mtime, go.

### Commit 3: Sweep folders left beside the lock

`sweep_tmp` also sweeps the lock's parent folder [E7] with `dirs` set, matching only `<lock name>.<hex>.tmp.<pid>`, by its existing rule [E6].

## Why it holds

**The property**: a lock is never broken while the Neovim that took it is running.

- **Whole once published.** The lock path only ever receives a folder holding a whole pid file, by one atomic rename [E12]; `take` returns `'ok'` only after reading its own pid back. A running holder's lock always reads as its pid.
- **Removed only as judged.** A missing pid file (a release mid-way, a crash, an older version) is acted on only by `rmdir`, which fails on a lock published since, never empty [E14]. A pid or torn file is re-read before the rename aside; a folder holding a file cannot be published over [E13], so a re-read match is the same folder unless another breaker removed it meanwhile.
- **Unreadable is held.** A failure other than `ENOENT` never reads as missing or torn, so EMFILE or EIO on a live holder's pid file times out instead of breaking it.

**Not covered**, as today: a dead lock judged by two breakers, the first removing it and a taker publishing between the second's re-read and its rename.

## Verify

### Tests

`scripts/test.sh test/test_lock.lua test/test_sim_lock.lua test/test_sim_kill.lua test/test_sim_power.lua test/test_sim_freeze.lua test/test_snapshots.lua` → exit 0

`scripts/test.sh` → exit 0

- [ ] (commit 1) `test_lock.lua`: a lock folder holding a pid file at publish → waited on and timed out, its private folder gone; an empty lock folder → taken (the 'no pid' case of the under-the-flock waited-on test inverts); the lock moved away between publish and read-back → taken again, fn run once. The never-breakable test fails only renames from the lock path.
- [ ] (commit 1) `test_sim_lock.lua`: the disk and the simulated fs agree on the private folder's steps, a rename onto a missing, an empty and a non-empty lock folder each reached over the default seeds.
- [ ] (commit 1) The kill, power-cut and freeze simulations pass over the default seeds with no coverage key dropped: keys the lock path can no longer reach (`pid_open`, `pid_write`, `pid_write_live`) are aimed at the private folder's pid open and write, per dl1m's shared hazards.
- [ ] (commit 2) `test_lock.lua`: a lock folder whose pid file is missing, empty, `1` with no newline, or `x\n`, at an mtime now, 20 s back and an hour ahead → with_lock runs its function and the folder is gone; its pid file's open failing with EMFILE → `Timed out waiting for the lock <loc.lock>` after about 1 s, the folder kept; a lock judged missing, then released and published by another taker before `break_lock` → the published lock kept, nothing moved aside.
- [ ] (commit 2) Simulations: a lock with no pid is broken at once with or without a clock step inside the attempt (kill's three clock-step tests fold into one; freeze's suspend tests at the pid open go); `step_in_attempt` stays reached.
- [ ] (commit 3) `test_snapshots.lua`, beside the existing sweep tests: a dead pid's `<lock>.<hex>.tmp.<pid>` folder an hour old is removed whole; a running process's (a real pid: the sweep asks the OS), a fresh one and a near-miss name are kept, in the repo and the stdpath layouts.

### Manual

- [ ] Restore `read_pid`'s old rule with the rest of commit 2 in place: the `1`-with-no-newline test times out.

### Code review

- Each rule of Why it holds holds in the finished code.

## Other steps

- [ ] (commit 2) The property and its rules in the comment above `take`; README: restart every Neovim after updating; `docs/journal.md`, Locking: the publish, no age rule, the older-version trade-off, and why the publish skips fsync, with this text:

  > **No fsync before the publish.** A lock only matters to running processes, which share the page cache: there the rename is atomic and the pid is whole before it. A power cut kills every holder, so any lock on disk afterwards is stale. Without an fsync the filesystem may keep the rename but not the pid file inside it (ext4 can commit a rename before the new file's data; POSIX orders nothing unsynced; `test/sim_fs.lua` models each change as lost until fsynced). Every outcome is cleared:
  >
  > | What survives the cut | What the next add sees | Result |
  > |---|---|---|
  > | Nothing | No lock | Takes it |
  > | The private folder, not renamed | No lock, a leftover folder | Takes it; a later startup sweeps the folder |
  > | The rename, the pid file missing or empty | A lock recording no Neovim | Clears it at once, then takes it |
  > | The rename and the whole pid | A lock naming a dead pid | Clears it, then takes it |
  >
  > An fsync would only turn the third row into the fourth, at the cost of an fsync on every add.

## Do not

- Do not read a failure other than `ENOENT` as missing: a live holder's lock would be broken on EMFILE (breaks Unreadable is held).
- Do not rename aside a lock judged missing: a release and a publish in between would be undone (breaks Removed only as judged).
- Do not sweep beside the lock by prefix alone: with `storage_dir` or `storage_file` that folder is the user's [E6][E7].

---

## Evidence

### Code

**E1.** `lock.lua` `take` makes the lock folder with `mkdir`, then writes `tostring(pid) .. '\n'` with one `fs.write` into its `pid` file, and returns `'ok'` only when the write was whole and `read_pid` then gives its own pid.

**E2.** `lock.lua` `stale` breaks a lock with a pid only when it is this process's or the store's `pid_alive` is false, and one with no pid when the folder's mtime is more than `STALE_SECONDS` (10) from the store's `time()`.

**E3.** `state.lua`'s default `pid_alive` service falls back to `log.pid_alive`, which counts every `kill(pid, 0)` error but ESRCH, EPERM included, as alive.

**E4.** `lock.lua` `with_mkdir` retries a lock that is not stale for `WAIT_MS` (1000), then returns `Timed out waiting for the lock <path>`.

**E5.** `file.lua` `read` returns nil and the libuv error name on a failed open or read (`ENOENT` for a missing file), and no name for a failed fstat or a read cut short.

**E6.** `maintenance.lua` `sweep_tmp` removes a `<name>.tmp.<pid>` entry whose pid `log.pid_alive` calls dead and whose mtime is over `TMP_MAX_AGE` (3600) s old, a folder only where `dirs` is set; in the review's own folder it matches exact names only.

**E7.** `location.lua` puts the lock at `local/lock` in the repo, `lock` in a stdpath or `storage_dir` folder, and `<file>.lock` beside `storage_file`.

### Lists

**E8.** `lock.lua` `read_pid` takes the part before the first newline: `grep -cF "snap.data:match('^[^\n]*')" lua/review/store/lock.lua` → prints `1`, after prints `0`

**E9.** `lock.lua` has the age rule: `grep -c 'STALE_SECONDS' lua/review/store/lock.lua` → prints `3`, after prints `0`

**E10.** `test/sim_check.lua` reads a lock's pid as the file's leading digits: `grep -cF "data:match('^%d+')" test/sim_check.lua` → prints `1`, after prints `0`

**E11.** `lock.lua` names a broken lock's aside folder `.stale-`: `grep -cF '.stale-' lua/review/store/lock.lua` → prints `1`, after prints `0`

### Outside

**E12.** GNU coreutils `mv -T` (rename(2)) of a folder onto an empty folder replaces it.
```sh scratch-repo
mkdir a b && echo 1 > a/pid
mv -T a b && cat b/pid
```
→ prints `1`

**E13.** GNU coreutils `mv -T` (rename(2)) of a folder onto a non-empty folder fails; POSIX rename() (Issue 8, pubs.opengroup.org, read 2026-11-29) allows EEXIST or ENOTEMPTY. Windows' error: not checked.
```sh scratch-repo
mkdir -p a b && echo 1 > a/pid && echo 2 > b/pid
mv -T a b
```
→ exit 1

**E14.** GNU coreutils `rmdir` of a non-empty folder fails.
```sh scratch-repo
mkdir d && echo 1 > d/pid
rmdir d
```
→ exit 1
