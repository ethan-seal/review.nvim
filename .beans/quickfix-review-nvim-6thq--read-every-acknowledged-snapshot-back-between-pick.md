---
# quickfix-review-nvim-6thq
title: Read every acknowledged snapshot back between picks in the kill, power-cut and descriptor-limit runs
status: draft
type: feature
created_at: 2026-11-29T21:46:05Z
updated_at: 2026-11-29T21:46:05Z
parent: quickfix-review-nvim-7rxr
---

## Review

**Decision: Every seeded kill, power-cut and descriptor-limit run reads back each snapshot an add acknowledged before every scheduler pick, through a store no simulated Neovim waits on.**
- The real snapshot read, cache off, over the simulated disk. A snapshot that is missing, corrupt or in another form fails the run at the pick after it went wrong, including the pick right after a kill or power cut, not at the end of the run.
- The reads a live Neovim makes in one step of four stay: they exercise its snapshot cache. Seeds keep their picks, kills and cuts.
- It also reads while a descriptor limit is active [E3].

| Situation | What you'll see |
|---|---|
| An acknowledged snapshot is missing or unreadable after a pick | `after pick <n>, the snapshot <sha> of the add of "<body>" reads back nothing` |
| It reads back other lines | `after pick <n>, the snapshot <sha> of the add of "<body>" reads back <lines>, saved from <lines>` |
| Every acknowledged snapshot reads back whole | the run passes as today, with the same picks; descriptor numbers in trace lines may shift |

**Breaks or can't be undone:** nothing.

**Not in this bean:** other between-step checks (epic quickfix-review-nvim-7rxr); the `crash` and `faults` runs that replace these runs (quickfix-review-nvim-sssq, -5imt, -mjua), which keep the registration.

**My choices, unconfirmed:** the two messages; no skip under a descriptor limit; the lines its file calls add to the trace are dropped.

**Terms:** *observer*: a function the scheduler calls before each pick, with every simulated Neovim parked. Code: `S.observe`.

**Background.** A simulated Neovim's file calls yield to the scheduler, so only a Neovim's own reads, one step in four [E7], and the end-of-run checks read acknowledged snapshots [E6]. A snapshot lost between two steps shows only if such a read lands after it. A call made off an actor's coroutine never yields [E1], so a check can read the disk between picks.

## The edit

### Commit 1: Let a run register checks the scheduler calls between picks

`S.observe(fn)` in `test/sim_fs.lua`: registers `fn()` and returns the function that unregisters it.
- `S.run` calls every registered function, in registration order, in each pass of its loop after the clock plan and `S.on_step`, before the pick, with every actor parked, on the main thread. That includes the pass that ends the run and a pass right after `S.on_step` killed an actor or cut the power.
- A raise fails `S.run` with the trace kept. Observers draw from no run's generator, change no file, directory, lock or `S.alive`, and use no live actor's store.
- The lines an observer's file calls add to the trace are removed after its pass, unless one raised.

### Commit 2: Read every acknowledged snapshot between picks

`check.observe_snapshots(S, ctx)` in `test/sim_check.lua` registers an observer. Its store is its own [E4] (`state.new` on `S.fs`, snapshot cache size 0, on the review `ctx.loc` or the default's, no pid in `S.alive`), made once per call.
- Each pass it gets every snapshot in `ctx.acked_snaps` and fails, with the messages in the table, when one reads back nothing or lines whose canonical form differs from the saved ones.
- The kill, power and fd-exhaustion runs call it next to `track_snapshot_writes`, once per run: each run has its own `S`.
- The reads in `check_gets` and `soft_gets` stay as they are.

## Why it holds

**Property.** An observed run picks, kills, cuts and times exactly as the same run unobserved, and each acknowledged snapshot is read back after every pick.

- **Rule O1, outside the schedule.** The observer's file calls run on the main thread, so they never yield, count in `S.calls`, set `S.pending` or touch `S.activity` [E1]; it draws from no generator.
- **Rule O2, nothing stamped.** Reading an existing file stamps nothing, so the clock, wake times and deadlines are unchanged [E2].
- **Rule O3, its own store.** The observer's store is in no actor's `Store:run` and not in `S.alive`, so it neither re-enters a live store nor makes a pid look alive [E5].

**Not covered:** descriptor numbers in trace lines (the observer's opens advance `S.next_fd`); no pick or kill point reads them [E8, E9].

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_lock.lua test/test_sim_writer.lua test/test_sim_kill.lua test/test_sim_power.lua test/test_sim_fds.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Observer: two actors run with and without an observer that opens, fstats, reads and closes a file each pass; picks, `S.calls`, `S.now_ns` and the trace (descriptor numbers aside) are equal.
- [ ] (commit 1) Observer: it runs in each pass including the last, after `S.on_step`'s kill, in registration order, never after its undo; a raise fails `S.run` with its message and its trace lines kept.
- [ ] (commit 2) Observer: a snapshot acknowledged, then removed from the disk → the first message; one read once, then overwritten with other lines → the second at the next pass, naming the pick, so no cache serves it.
- [ ] (commit 2) Observer: with an EMFILE limit of 0 active on every actor, it still reads the snapshots and passes.

### Manual

- [ ] (commit 2) Interleavings unchanged: a throwaway script (not committed) loads each test file with its `run` exposed and writes the traces of seeds 1 to 50 for kill, power and fd exhaustion, once on the tree before commit 1 and once after commit 2. With `sed -E 's/fd [0-9]+/fd N/g'` applied to both, the files are identical; this needs the old code, so it is not a test. Record each property's wall time before and after.
- [ ] (commit 2) Negative check, uncached path: in `snapshots.lua` `get`, return nil after the file read for shas starting with `a`. The three properties fail with the first message, at a pick, before any live Neovim's read need land. Then break the cache hit instead (return the wrong lines): the in-Neovim reads fail on stores of size 1 and 8, the observer does not.

### Code review

- [ ] Each rule holds in the finished code: the observer calls no `S.new_store`, no run generator, and no file call that writes or stamps.

## Other steps

- [ ] (commit 1) Put the property and rules O1 to O3 in the `test/sim_fs.lua` header beside the kill and power-cut rules, and add the observer to the failing-seed bullet's list of rules.

## Do not

- Do not read a snapshot through a live actor's store or one from `S.new_store`: the first re-enters it, the second marks a pid alive (Rule O3).
- Do not draw cache sizes or anything else from a run's generators in the observer (Rule O1).
- Do not delete the in-Neovim reads: they are the only reads that exercise the caches.

---

## Evidence

### Code

**E1.** `sim_fs.lua` `turn` returns at once when `coroutine.running()` is nil, before it sets `S.pending` or counts `S.calls`, and `S.run` sets `S.actor` to nil after each resume.

**E2.** `sim_fs.lua` `fs.open` of an existing file for `'r'`, `fs.fstat`, `fs.read` and `fs.close` call no `tick`, and `file.lua` `read` makes only those calls.

**E3.** `sim_fs.lua` `fd_fault` returns nil when `S.actor` is nil, and counts only handles in `S.handles`, so an observer's open never fails under a limit and its handle is closed before the next actor's open.

**E4.** `snapshots.lua` `get` reads the review and the fs of the current store (`Store:run` makes one current) and caches up to its snapshot cache size.

**E5.** `sim_fs.lua` `S.new_store` sets `S.alive[pid]`; `state.new` alone does not, as `test_sim_writer.lua` uses it.

**E6.** `sim_check.lua` `M.add` pushes `{ body, sha, lines }` onto `ctx.acked_snaps` once `store.add` returned success, and only with `ctx.snap_rng`; `check_gets` compares canonical forms.

### Lists

**E7.** Only the kill, power and fd-exhaustions runs read snapshots in a live store: `rg -l 'check_gets|soft_gets' test | sort`
```expect
test/sim_check.lua
test/test_sim_fds.lua
test/test_sim_kill.lua
test/test_sim_power.lua
```

**E8.** None of the three runs reads the trace by index or length: `rg -c '#S\.trace|S\.trace\[' test/test_sim_kill.lua test/test_sim_power.lua test/test_sim_fds.lua` → exit 1

**E9.** `test_sim_fds.lua` reads `S.next_fd` once, in a fixed test: `rg -c 'next_fd' test/test_sim_fds.lua` → prints `1`
