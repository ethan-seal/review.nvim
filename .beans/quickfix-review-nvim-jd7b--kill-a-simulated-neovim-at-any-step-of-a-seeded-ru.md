---
# quickfix-review-nvim-jd7b
title: Kill a simulated Neovim at any step of a seeded run
status: todo
type: feature
priority: normal
created_at: 2026-11-20T17:13:02Z
updated_at: 2026-11-22T01:33:54Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-y4uh
    - quickfix-review-nvim-4dx6
---

## Review

**Decision: Let a test kill any Neovim at any step of a seeded run on a fake disk, then check the review survives.**

- Crash-consistency testing: a process dies mid-save, without cleanup, and another Neovim opens the review.
- Tests only: you see no change in use.
- The real-process lock tests in `test/test_lock.lua` stay as they are.

| Situation | What you'll see |
|---|---|
| A kill test finds the review wrong after a Neovim was killed | `killed store: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the kill among them, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** power loss (unsynced bytes lost), not planned; the mkdir-only lock fallback, not planned; the simulator, two writers and its oracle, quickfix-review-nvim-y4uh and quickfix-review-nvim-4dx6; whether a real kernel can tear a pid file, finding quickfix-review-nvim-bccp; a kill during `qfr.lua adopt`, whose snapshot copy into a project outside Git writes straight to its final name [E8], finding quickfix-review-nvim-gbg3.

**My choices, unconfirmed:** the property is `killed store`, in `test/test_sim_kill.lua`.

**Background.** After y4uh and 4dx6, stores run as coroutines on one simulated fs that yield at each fs call and wait; every file call of the store, the lock's pid file and temp removal included, goes through quickfix-review-nvim-y8pj's fs, and each store's process identity (pid, pid-alive check), held locks and clock come from 4g2z. The lock breaks a mkdir lock whose pid is dead, or with no pid once older than `STALE_SECONDS` [E1][E5]; a dead holder's pid reused by a live process blocks writes [E4].

## The edit

### Commit 1: Kill a store in the simulator

A kill is the simulated kernel ending a process: the scheduler drops the actor at its pending call and never resumes it, so none of its code runs again: no `release`, no `rmdir`, no temp removal. Its tests start `test/test_sim_kill.lua`.

- The fs closes every description that actor opened, releasing their flocks [E4]; files, directories and bytes stay.
- A pending write of any file (segment append, temp, pid file) lands a seeded prefix of its bytes, 0 to all; a pending rename, link, mkdir, rmdir or unlink happens whole or not at all; a `mkdirp` is one mkdir per missing level, each its own step (Rule 1).
- A shared process table marks the pid dead for every store; a later store can be given it.
- Each fs call stamps the times a real kernel would, from the stores' clock: a new entry's own mtime and ctime, a directory included; its parent's on each create or remove; a file's on write; an inode's ctime, under every name, on link and unlink (Rule 2).

### Commit 2: Check the review after a kill

`killed store`, in `test/test_sim_kill.lua`, runs two stores with seeded adds and syncs and a low `segment_max_bytes`, kills one at a seeded point, lets the survivor finish, then opens store C, optionally on the dead pid. Expected comments come from `gen.oracle` of the final files [E3] and the acknowledged adds, not the production reducer. The lock property expects today's behaviour [E1][E4], and treats a torn pid file naming a live store like a reused pid [E7]. A torn temp is never renamed or linked (its actor never resumes), so its target is unchanged [E6]. Leftover temps and `.stale-*` directories are not checked.

## Why it holds

**Property.** After a kill, the files hold what the dead Neovim would leave on a real kernel, so the checks against them judge production code, not the simulator.

- **Rule 1, torn at a write only.** A real kernel makes each rename, link, mkdir, rmdir or unlink of a killed process atomic. A cut between calls leaves each call whole or absent. Every byte write is a segment append [E2], a temp [E6], the pid file [E7] or adopt's copy of snapshots and staged segments (gbg3) [E10], so the torn bytes a reader can meet are a segment's tail and a pid file; a torn temp never reaches its name.
- **Rule 2, one clock.** Every timestamp `stale` and the reader's stat identity read, and every lock wait's deadline and sleep, run on the one simulated clock that `os.time` and `uv.hrtime` read [E1][E5][E9]: a lock directory's mtime from its mkdir on, and a segment's ctime when another of its names is removed.

**Not covered:** the wait for the parent to reap: the kill marks the pid dead at once, as a parent that reaps at once would; a slow reaper only delays the break.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_kill.lua test/test_sim_writer.lua test/test_sim_journal.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) A store killed holding the flock, the mkdir lock and mid-append → another description's `LOCK_EX|LOCK_NB` succeeds, the lock directory and its pid file stay, the segment holds the seeded prefix, the pid reads dead. Killed between mkdir and the pid file's open → the directory's mtime is its mkdir's clock; after that open, before its close → an empty pid file (no pid). Killed between a segment's link and its temp's removal → a later removal of that temp changes the segment's ctime. Mid-write of a temp or pid file → the seeded prefix; at a rename → the old name or the new, not both or neither; mid-`mkdirp` → the levels made so far.
- [ ] (commit 2) A kill mid-write of a snapshot or new-segment temp → its target unchanged or absent; a later store on the dead pid removes or truncates that temp and writes it anew [E6].
- [ ] (commit 2) The killed store's in-flight events present in the files → a prefix of them, each whole; the rest sits after the segment's last `\n` until a later append makes it one undecodable line, or completes an event missing only its `\n`; in a segment sealed at once it stays there [E2].
- [ ] (commit 2) C's comments, and the survivor's after a sync → equal `gen.oracle` of the final files and include every add that returned success.
- [ ] (commit 2) The first lock attempt made alone after the kill, by the survivor or C → succeeds within its deadline, a dead-pid lock directory broken. Exceptions [E1], documented for pid reuse [E4]: no pid → `Timed out waiting for the lock <loc.lock>` while the directory is at most `STALE_SECONDS` old throughout the wait, then succeeds; the pid reused by a live store other than the taker, or a torn pid file whose digit prefix names one [E7] → times out until that store takes the lock or dies; a torn pid file with no digits → the no-pid case.
- [ ] (commit 2) Over the default seeds, kills land between mkdir and the pid write, mid-pid-write with a prefix naming a live store, under both locks, mid-append, mid-write of each temp kind, between a link and its temp's removal, during a seal and a break; C and a third store each reuse the pid. One seed run twice → the same trace.

### Manual

- [ ] (commit 2) Let the kill resume the store with an error. The coverage check for a dead-pid lock directory left by a kill in the locked function fails.

## Other steps

- [ ] (commit 1) Put the property and the rules in a comment where the simulator kills an actor.

## Do not

- Do not kill by raising an error in the coroutine: inside the locked function `with_mkdir`'s pcall then releases the lock, so a kill there never leaves a dead-pid lock (Commit 1).
- Do not leave a directory's mtime at its mkdir: an empty pid file created later makes the simulated lock age early, and a store breaks a lock a real kernel would make it wait on (Rule 2).

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/lock.lua` `stale`, in order:
1. no lock directory: not stale;
2. no pid: stale when `os.time()` minus the directory's `mtime.sec` exceeds `STALE_SECONDS` (10);
3. this process's pid: stale;
4. otherwise stale when `log.pid_alive` is false.

**E2.** `lua/quickfix-review/log.lua` `append` writes its events (JSON, newlines escaped) in one `fs_write`, prefixed by `\n` when the file does not end in one, succeeding only after its fsync; readers ignore bytes after the last `\n`.

**E3.** `test/gen_journal.lua` `oracle` folds only complete lines, skipping one that is not an object with a string op, as `lua/quickfix-review/log.lua` `parse` does; `segment.create` links only a whole, fsynced temp.

**E4.** `docs/journal.md`: a dead holder's pid reused by a live process makes writes time out until the directory is removed; closing the flock's fd releases the flock.

**E5.** `lua/quickfix-review/store/lock.lua` `with_lock` holds the flock's fd open around `with_mkdir`; each waits up to `WAIT_MS` (1000) by `uv.hrtime`, then returns `Timed out waiting for the lock <path>`; `with_mkdir` breaks a stale lock at once.

**E6.** `lua/quickfix-review/storage.lua` `atomic_write` (snapshots, `export`'s file) and `lua/quickfix-review/store/segment.lua` `create_file` (new segments, seeded `.gitignore`/`.gitattributes`) write a temp `<name>.tmp.<pid>` (in a repo under `local/tmp`; a segment's is `<events dir>.tmp.<pid>`), then rename or link it into place, first truncating or removing an old temp of that name.

**E7.** `lua/quickfix-review/store/lock.lua` `take` writes `<pid>\n` to `<lockdir>/pid` in one buffered write; `read_pid` takes `tonumber` of the first line: a strict digit prefix reads as another pid, all digits as the same, an empty file as no pid; `break_lock` rereads the pid before breaking.

**E8.** `lua/quickfix-review/store/adopt.lua` `copy_snapshots` without `tmp_dir` writes each snapshot straight to `<to>/<sha>` and skips a name that already exists; `lua/quickfix-review/store/location.lua` `ensure_tmp` gives no `tmp_dir` outside a Git repo.

**E9.** `lua/quickfix-review/store/reader.lua` `sealed_changed` compares a segment's stat identity, ctime included.

### Lists

**E10.** Files in `lua` that write bytes, but stdout's `lua/quickfix-review/cli.lua`.
```sh
rg -n --sort path "fs_write\(|:write\(" lua -g '!cli.lua' | cut -d: -f1
```
```expect
lua/quickfix-review/log.lua
lua/quickfix-review/storage.lua
lua/quickfix-review/store/adopt.lua
lua/quickfix-review/store/lock.lua
lua/quickfix-review/store/segment.lua
```
