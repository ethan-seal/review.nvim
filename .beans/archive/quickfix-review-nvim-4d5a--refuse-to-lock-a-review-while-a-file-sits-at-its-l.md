---
# quickfix-review-nvim-4d5a
title: Refuse to lock a review while a file sits at its lock path
status: completed
type: bug
priority: normal
created_at: 2026-11-29T15:56:45Z
updated_at: 2026-11-29T18:26:31Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-w7n0
---

## Review

**Symptom**: With a file at the review's lock path, adds fail with `Timed out waiting for the lock <path>`; if the file is over 10 s old, it is silently renamed to `lock.stale-<pid>-<hex>` instead.

**Decision: A file or link at the review's lock folder is refused at once, telling you to remove it, and never touched.**

- A blocked path cannot be waited out, and moving your file aside is not the plugin's to do [E1][E2].
- Every change to the comments (add, edit, delete, reply, adopt) refuses until the file is gone [E3][E7]; opening and showing comments work as before.

| Situation | What you'll see |
|---|---|
| A file at the lock folder's path (`.review/local/lock` in a repo), and you change a comment | The error `review: The review's lock <path> is a file, not a folder. Remove it and try again.` at once; the file stays |
| A symbolic link there, to a folder or nowhere | The same, with `is a symbolic link, not a folder` |
| You remove it | The next change works |

**Breaks or can't be undone:** a file there that is renamed aside today stays and blocks changes until you remove it.

**Not in this bean:** a file or folder at the flock file `journal.lock`, not planned; the unreadable-lock rule and the re-read before a break, quickfix-review-nvim-w7n0.

**My choices, unconfirmed:** both messages; links refused even when they point to a folder; no warning on startup or reads.

**Background**: `unlock` through a link deletes its target's pid file [E2]. quickfix-review-nvim-w7n0 makes an unreadable pid count as held, so a file there would then time out for good. The simulated fs answers `ENOENT` below a file where the OS gives `ENOTDIR` [E5][E9].

**Root cause**:

1. `take`'s mkdir fails `EEXIST` on the file, so the lock reads busy [E1].
2. `stale` cannot read its pid and judges it by mtime [E2]: under 10 s the add times out [E1]; over, `break_lock` renames the file aside [E2].

**Reproduction**: in `test_lock.lua`, a file at `loc.lock`: `with_lock` returns false and times out; 20 s old, it is renamed aside and the function runs.

**Expected**: `with_lock` returns false and the refusal; the function does not run, the file stays.

## The edit

### Commit 1: Name the missing-path failure in the simulated fs

`sim_fs.lua` gets `missing(path)` beside `fail`, returning `fail('ENOENT', path)`; every `ENOENT` return in `fs.open`, `stat_path`, `mkdir`, `rmdir`, `unlink`, `rename`, `link`, `realpath`, `list` and `entries` goes through it [E5]. Nothing else changes.

### Commit 2: Report ENOTDIR below a file in the simulated fs

`missing` returns `ENOTDIR` when a proper ancestor of its path is a file, as the kernel does [E9]. `test_sim_lock.lua`'s `steps` and `run` gain a step that creates a plain file at the lock path and one that stats its pid path, compared with the disk [E6]; the rule goes in `sim_fs.lua`'s header model.

### Commit 3: Refuse a lock path that is not a folder

`with_mkdir`, which both backends take the mkdir lock through [E3], lstats the lock path [E4] after every attempt that did not take the lock: an entry that is not a directory returns false and the message at once, with no staleness judgement, wait or rename, and the entry is never touched. A path gone by then is retried as today. The attempt that takes the lock makes no extra call.

### Commit 4: Check the refusal in the simulation

`plain file at the lock`, in new `test/test_sim_lock_file.lua`, listed in `test/run.lua` after `test_sim_lock.lua` [E8]. Two stores take seeded adds and syncs; at a seeded pick with no lock folder and its parent made, a plain file is planted at the lock path with `S.bind`, and at a later one removed with `S.fs.unlink`. A wrapper on `lock.with_lock` expects every call overlapping the file to return ok or the refusal, never a timeout, within a tenth of the wait, and no function to run while the file is there. The simulator has no links [E4]: the link message is tested on the disk only.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_lock.lua test/test_lock.lua test/test_sim_lock_file.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 2) `test_sim_lock.lua`: with the plain-file steps, the simulation gives the disk's code at every step, `ENOTDIR` for the pid path below the file, over the default seeds, some seed taking them.
- [ ] (commit 3) `test_lock.lua`: a file at `loc.lock`, fresh and 20 s old → `with_lock` returns false and the file message with `loc.lock`, its function not run, within 100 ms, the file's bytes and inode unchanged, nothing named `.stale-` beside it; the same with the mkdir lock alone; after the file is removed the function runs.
- [ ] (commit 3) `test_lock.lua`: a symbolic link to a folder holding a dead pid, and a dangling one → false and the link message, the link and the folder's pid file untouched.
- [ ] (commit 4) Over the default seeds every call overlapping the file is ok or the refusal; the file is never renamed or changed; the files hold exactly the acknowledged adds (`gen.oracle`) after a final sync; coverage keys `refused`, `refused_in_flight` (the refused call began before the file was planted) and `retaken` are each reached; one seed run twice gives the same trace; a forced failure reports `QFR_SEED=<n>`.

### Manual

- [ ] (commit 3) In a real Neovim on a repo, `touch .review/local/lock`, then add a comment: the notification shows the message and the file stays; `rm` it and add again: the comment is added. Judges how the message reads.
- [ ] (commit 3) Remove the check from `with_mkdir`: the new `test_lock.lua` tests fail.

## Other steps

- [ ] (commit 3) `docs/journal.md`, Locking: the refusal and why the plugin never moves a non-folder.

## Do not

- Do not `stat` the lock path: a link to a folder would read as a folder, and `break_lock` would move the link and delete its target's pid file [E2].

---

## Evidence

### Code

**E1.** `lua/review/store/lock.lua` `take` returns `'busy'` when `fs.mkdir` of the lock path fails `EEXIST`, whatever kind of entry holds the path; `with_mkdir` then retries a lock that is not stale until `WAIT_MS` (1000) and returns `Timed out waiting for the lock <path>`.

**E2.** `lua/review/store/lock.lua` `stale` stats the lock path with `fs.stat`, which follows a link (a dangling link fails it, so it is never judged stale), reads `<lock>/pid` through `read_pid`, and with no pid judges the entry by its mtime against `STALE_SECONDS` (10); `break_lock` renames whatever is at the lock path aside, and `unlock` unlinks `<aside>/pid` (through a link) and rmdirs, ignoring both results.

**E3.** `lua/review/store/sync.lua` `mutate_at` takes the lock through `journal.locked`, which calls `lock.with_lock`; `store.lua` runs each change to the comments through it; `sync_data` takes none; `adopt.lua` calls `lock.with_lock` itself; `with_lock` takes the mkdir lock through `with_mkdir` under the flock and alone.

**E4.** `lua/review/file.lua` `M.disk` has `lstat`, which the simulator answers with a `stat` of its own (`test/sim_fs.lua` `fs.lstat`: the simulator has no symlinks).

**E5.** `test/sim_fs.lua` `fs.open`, `stat_path`, `mkdir`, `rmdir`, `unlink`, `rename`, `link`, `realpath`, `list` and `entries` fail `ENOENT` when a path or its parent directory is missing, a parent that is a file included.

**E6.** `test/test_sim_lock.lua` `steps` and `run` take seeded directory steps (`mkdir`, `rmdir`, `pid`, `unlink`, `rename`) and compare the disk's and the simulation's libuv code for each; it has no step that creates a plain file or stats a path.

### Lists

**E7.** `sync.lua` reaches the lock only through `journal.locked`: `rg -c 'journal\.locked' lua/review/store/sync.lua` → prints `1`

**E8.** `test/run.lua` lists the simulated test files: `rg -c "'test/test_sim_" test/run.lua` → prints `8`, after prints `9`

### Outside

**E9.** Linux open(2) (man-pages): `ENOTDIR` when a component of the path used as a directory is not one; checked on Linux 6.18 on 2026-11-29: `cat f/pid` on a regular file `f` fails `Not a directory`.
