---
# quickfix-review-nvim-djkn
title: Cut the power at any step of a seeded run
status: draft
type: task
priority: normal
created_at: 2026-11-22T20:51:54Z
updated_at: 2026-11-22T21:02:50Z
blocked_by:
    - quickfix-review-nvim-6ttv
    - quickfix-review-nvim-fy4w
    - quickfix-review-nvim-7crw
---

## Review

**Decision: Let a test cut the power at any step, keep only what a real disk surely saved, reboot, and check saved comments survive.**

- A power cut can lose recent saves, and new or deleted files, that a killed Neovim would keep.
- Tests only: you see no change in use.
- The test disk acts like a real one: a file's text is safe once the plugin forces it to disk, and a new, renamed or deleted file is safe once the plugin forces its folder to disk.

| Situation | What you'll see |
|---|---|
| A power-loss test finds the review wrong after a reboot | `power loss: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the power cut among them, what survived it, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** a disk that acknowledges a flush it did not do, or tears a sector, not planned; snapshots, which the simulated tests don't write, not planned; the clocks, quickfix-review-nvim-6ttv; the in-repo layout, quickfix-review-nvim-fy4w; flushing a new review's directories, quickfix-review-nvim-7crw.

**My choices, unconfirmed:** the property is `power loss`, in `test/test_sim_power.lua`; unsaved changes survive oldest first, file by file and folder by folder; after a reboot a crashed Neovim's process number may belong to another running program.

**Background.** `test/sim_fs.lua` makes every change visible at once and its fsync only records the call [E1]. `log.append` fsyncs before reporting success [E2]; a new segment is fsynced, then its directory and that directory's parent [E3]; the lock's directory and pid file are never fsynced [E4]. After quickfix-review-nvim-7crw, every directory the plugin makes is fsynced into its parent.

## The edit

### Commit 1: Keep durable state in the simulator

The simulated disk keeps, beside what processes see, what a power cut would leave: each file inode's bytes as of its last fsync, and each directory inode's entries as of its last fsync (Rule P1). State made before the run, by `S.new`, `S.mkdirs` or a test's `S.bind`, is durable. `S.power_loss()` cuts the power: every actor ends as `S.kill` ends it, then the visible fs becomes the durable one plus, for each file and each directory, a seeded oldest-first prefix of its changes since that fsync. An inode keeps the times and mode it last held. Then the reboot: no description or flock remains, the process table is empty, the monotonic clock restarts at 0 and the wall clock goes on (Rule P2).

### Commit 2: Check the review after a power loss

`power loss`, in `test/test_sim_power.lua`, runs two stores with seeded adds and syncs and a low `segment_max_bytes` on a review the run creates, cuts the power at a seeded point, then opens store C, sometimes beside a live store given a pid the lock names. Expected comments come from `gen.oracle` of the surviving segments copied out of the simulator, as `test_sim_kill.lua` does [E6], and every add that returned success before the cut. Lock attempts after the reboot expect today's rules [E5][E7].

## Why it holds

**Property.** After a cut, the files hold what a POSIX disk may keep, so the checks judge the plugin's fsync discipline, not the simulator.

- **Rule P1, only fsync promises.** A change survives for certain only once fsynced: bytes by their inode's fsync, an entry by its directory inode's, so a hard link or a rename keeps what was promised. Every later change may be lost, from the first unflushed one of its file or directory on [E8].
- **Rule P2, a reboot forgets processes.** Flocks, descriptors and pids do not outlive the power; the lock's directory and pid file are files, so they stay as Rule P1 leaves them [E4].

**Not covered:** a filesystem that reorders directory changes across directories in ways an in-order prefix per directory cannot show.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_power.lua test/test_sim_kill.lua test/test_sim_writer.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) Writes since a file's last fsync → after a cut, its fsynced bytes plus a seeded prefix of them; fsynced → all of them. A link whose directory was fsynced after it → kept; not → kept or lost, seeded; a directory never fsynced into its parent → may vanish with all under it; setup state → kept. After the reboot: no flock held, every pid dead, `hrtime` 0, `time()` past the cut.
- [ ] (commit 2) C's comments → equal `gen.oracle` of the surviving segments and include every add that returned success before the cut.
- [ ] (commit 2) The first lock attempt made alone after the reboot [E5]: a dead pid or C's own → broken, the attempt succeeds; no pid, the directory at most `STALE_SECONDS` old → `Timed out waiting for the lock <loc.lock>`, and an attempt once it is older succeeds; a pid now live, a torn pid file's digit prefix included → times out until that process dies [E7].
- [ ] (commit 2) Over the default seeds, cuts land mid-append, between an append's fsync and its return, between a segment's link and its directory's fsync, while the first add creates the review's directories, under both locks and mid pid write; one seed run twice → the same trace.

### Manual

- [ ] (commit 2) Remove the fsync from `log.append`. The property fails on a lost acknowledged add.

## Other steps

- [ ] (commit 1) Put the property and the rules in a comment where the simulator cuts the power.

## Do not

- Do not weaken the disk model when a seed loses an acknowledged add on today's code: that is a plugin bug. Stop the bean as blocked with the seed and steps, so its fix is filed first (Rule P1).
- Do not key durable state by path: a lock directory renamed aside and remade would mix two holders' entries (Rule P1).

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `fs.fsync` only records the call; every write and directory change is visible to all actors as it happens.

**E2.** `lua/quickfix-review/log.lua` `append` writes its events in one `fs.write`, then fsyncs and closes, and reports success only after both.

**E3.** `lua/quickfix-review/store/segment.lua` `create_file` writes and fsyncs a temp, links it to its name, unlinks the temp and fsyncs the name's directory; `create` then fsyncs that directory's parent.

**E4.** `lua/quickfix-review/store/lock.lua` `take` makes the lock directory and writes its pid file with no fsync of either.

**E5.** `lua/quickfix-review/store/lock.lua` `stale`, in order: no lock directory, not stale; no pid, stale past `STALE_SECONDS` (10) of wall-clock age; the store's own pid, stale; otherwise stale when the pid is dead. Each attempt gives up after `WAIT_MS` (1000) on `hrtime`.

**E6.** `test/gen_journal.lua` `oracle` reads a directory on the real disk and folds only complete lines that decode to an object with a string op.

**E7.** `docs/journal.md`: a dead holder's pid reused by a live process makes writes time out until the lock directory is removed.

### Outside

**E8.** fsync(2) (man-pages, read 2026-11-22): fsyncing a file does not ensure that the entry in the directory containing it has reached disk; that needs an explicit fsync of the directory.
