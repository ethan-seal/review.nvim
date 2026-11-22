---
# quickfix-review-nvim-jd7b
title: Kill a simulated Neovim at any step of a seeded run
status: completed
type: feature
priority: normal
created_at: 2026-11-20T17:13:02Z
updated_at: 2026-11-22T18:50:13Z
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

**Not in this bean:** power loss (unsynced bytes lost), not planned; the mkdir-only lock fallback, not planned; a kill mid snapshot write, since snapshots are written straight through `vim.uv`, outside the simulated fs [E12], not planned; whether a real kernel can tear a pid file, finding quickfix-review-nvim-bccp; a kill during `qfr.lua adopt`, whose snapshot copy into a review outside the repo writes straight to its final name [E8], finding quickfix-review-nvim-gbg3.

**My choices, unconfirmed:** the property is `killed store`, in `test/test_sim_kill.lua`; each fs call that stamps a time advances the simulated clock by 1 µs.

**Background.** `test/sim_fs.lua` runs stores as coroutines on one simulated fs, each yielding at every fs call and wait (`S.run`); a store's journal and lock files are reached through its fs service [E11], and its pid, `pid_alive`, clock and wait are services too (`store/state.lua` `M.new`). The lock breaks a mkdir lock whose pid is dead, or with no pid once older than `STALE_SECONDS` [E1][E5]; a dead holder's pid reused by a live process blocks writes [E4].

## The edit

### Commit 1: Build simulated stores in one place

A move with no change: the store builder copied in `test/test_sim_writer.lua` and `test/test_sim_journal.lua` (`new_store`) becomes `S.new_store(rng, pid)` in `test/sim_fs.lua`, and `M.new` starts `S.now_ns` at 0. `pid_alive` stays true, `wait` still advances `S.now_ns`, `tick` still stamps; both files call `S.new_store`, and every existing test passes unchanged.

### Commit 2: Kill a store in the simulator

The simulated kernel gains process death: `S.kill(name)` ends an actor at the fs call it is parked on, and the scheduler never resumes it, so none of its code runs again: no `release`, no `rmdir`, no temp removal. Its tests start `test/test_sim_kill.lua`, run from `test/run.lua`.

- The fs closes every description that actor opened, releasing their flocks [E4]; files, directories and bytes stay.
- A pending write lands a seeded prefix of its bytes, 0 to all; any other pending call never happens (Rule 1).
- A process table on `S` marks the pid dead; a store's `pid_alive` reads it, and a later store can be given that pid.
- One clock, `S.now_ns`, read by `S.new_store`'s `hrtime`, `gettimeofday` and `time`, stamps every time as a kernel would: a new entry's mtime and ctime; its parent directory's on each create or remove in it; a file's on write; an inode's ctime on link and unlink (Rule 2) [E10]. The tests that stamp or order by `S.tick()` and `S.clock` directly (`test_sim_reader.lua`'s editor, `test_sim_journal.lua`'s rewrites and lock stamps) use that clock too.

### Commit 3: Check the review after a kill

`killed store`, in `test/test_sim_kill.lua`, runs two stores with seeded adds and syncs and a low `segment_max_bytes`, kills one at a seeded point, lets the survivor finish, then opens store C, optionally on the dead pid. Expected comments come from `gen.oracle` of the final files [E3] and the acknowledged adds, not the production reducer. The lock property expects today's behaviour [E1][E4], and treats a torn pid file naming a live store like a reused pid [E7]. A torn temp is never linked (its actor never resumes), so its segment is unchanged [E6]. Leftover temps and `.stale-*` directories are not checked.

## Why it holds

**Property.** After a kill, the files hold what the dead Neovim would leave on a real kernel, so the checks against them judge production code, not the simulator.

- **Rule 1, torn at a write only.** A real kernel makes each rename, link, mkdir, rmdir or unlink of a killed process atomic, and a call never made leaves nothing. Every byte write a store makes on the fs is a segment append [E2], a new segment's temp [E6] or the pid file [E7] [E11], so the torn bytes a reader can meet are a segment's tail and a pid file; a torn temp never reaches its name.
- **Rule 2, one clock.** Every timestamp `stale` and the reader's stat identity read, and every lock wait's deadline, run on the clock the stores read [E1][E5][E9]: a lock directory's mtime moves when its pid file is created, and a segment's ctime when its temp name is removed.

**Not covered:** the wait for the parent to reap: the kill marks the pid dead at once, as a parent that reaps at once would; a slow reaper only delays the break.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_kill.lua test/test_sim_writer.lua test/test_sim_journal.lua test/test_sim_reader.lua test/test_sim_lock.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 2) A store killed holding the flock, the mkdir lock and mid-append → another description's `LOCK_EX|LOCK_NB` succeeds, the lock directory and its pid file stay, the segment holds the seeded prefix, the pid reads dead. Killed between mkdir and the pid file's open → the directory's mtime is its mkdir's; after that open, before its write lands → an empty pid file (no pid) and the directory's mtime is the open's. Killed between a segment's link and its temp's removal → a later removal of that temp changes the segment's ctime. At a rename or link → not done.
- [ ] (commit 3) A kill mid-write of a new segment's temp → that segment absent or another store's; a later store on the dead pid removes that temp and writes it anew [E6].
- [ ] (commit 3) The killed store's in-flight events present in the files → a prefix of them, each whole; the rest sits after the segment's last `\n` until a later append makes it one undecodable line, or completes an event missing only its `\n`; in a segment sealed at once it stays there [E2].
- [ ] (commit 3) C's comments, and the survivor's after a sync → equal `gen.oracle` of the final files and include every add that returned success.
- [ ] (commit 3) The first lock attempt made alone after the kill, by the survivor or C → succeeds within its deadline, a dead-pid lock directory broken. Exceptions [E1], documented for pid reuse [E4]: no pid → `Timed out waiting for the lock <loc.lock>` while the directory is at most `STALE_SECONDS` old throughout the wait, then succeeds; the pid reused by a live store other than the taker, or a torn pid file whose digit prefix names one [E7] → times out until that store takes the lock or dies; a torn pid file with no digits → the no-pid case.
- [ ] (commit 3) Over the default seeds, kills land between mkdir and the pid write, mid-pid-write with a prefix naming a live store, under both locks, mid-append, mid-write of a segment temp, between a link and its temp's removal, during a seal and a break; C and a third store each reuse the pid. One seed run twice → the same trace.

### Manual

- [ ] (commit 3) Let the kill resume the store with an error. The coverage check for a dead-pid lock directory left by a kill in the locked function fails.

## Other steps

- [ ] (commit 2) Put the property and the rules in a comment where the simulator kills an actor.

## Do not

- Do not kill by raising an error in the coroutine: inside the locked function `with_mkdir`'s pcall then releases the lock, so a kill there never leaves a dead-pid lock (Commit 2).
- Do not stamp from a counter of its own: a lock directory then ages on fs calls, not on the stores' clock, and a no-pid lock is broken early or never (Rule 2).

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/lock.lua` `stale`, in order:
1. no lock directory: not stale;
2. no pid: stale when the store's `time()` minus the directory's `mtime.sec` exceeds `STALE_SECONDS` (10);
3. the store's own pid: stale;
4. otherwise stale when the store's `pid_alive` is false.

**E2.** `lua/quickfix-review/log.lua` `append` writes its events in one `fs.write`, prefixed by `\n` when the file does not end in one; readers ignore bytes after the last `\n`.

**E3.** `test/gen_journal.lua` `oracle` folds only complete lines that decode to an object with a string op.

**E4.** `docs/journal.md`: a dead holder's pid reused by a live process makes writes time out until the directory is removed; the kernel releases the flock when its holder exits.

**E5.** `lua/quickfix-review/store/lock.lua` `with_lock` holds the flock's fd open around `with_mkdir`; each waits up to `WAIT_MS` (1000) by the store's `hrtime`, then returns `Timed out waiting for the lock <path>`; `with_mkdir` breaks a stale lock at once.

**E6.** `lua/quickfix-review/store/segment.lua` `create` writes a new segment to the temp `<events dir>.tmp.<pid>` through `create_file`, which unlinks an old temp of that name, writes and fsyncs it, links it to its name, then unlinks it.

**E7.** `lua/quickfix-review/store/lock.lua` `take` writes `<pid>\n` to `<lockdir>/pid` in one `fs.write`; `read_pid` takes `tonumber` of its first line: a strict digit prefix is another pid, an empty file none.

**E8.** `lua/quickfix-review/store/adopt.lua` `copy_snapshots` without `tmp_dir` writes each snapshot straight to `<to>/<sha>`; `lua/quickfix-review/store/location.lua` `ensure_tmp` gives no `tmp_dir` for a review outside the repo.

**E9.** `lua/quickfix-review/store/reader.lua` `sealed_changed` compares a segment's stat identity, ctime included.

**E10.** `test/sim_fs.lua` `M.new` stamps times from its own counter (`tick`), not the stores' clock; ctime is always mtime; only mkdir stamps a directory; link and unlink stamp nothing.

### Lists

**E11.** Files in `lua` that write bytes through an fs.
```sh
rg -l --sort path "fs\.write\(" lua
```
```expect
lua/quickfix-review/log.lua
lua/quickfix-review/store/lock.lua
lua/quickfix-review/store/segment.lua
```

**E12.** Files in `lua` that call `vim.uv`'s write directly.
```sh
rg -l --sort path "uv\.fs_write\(" lua
```
```expect
lua/quickfix-review/file.lua
lua/quickfix-review/storage.lua
lua/quickfix-review/store/adopt.lua
```
