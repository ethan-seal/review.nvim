---
# quickfix-review-nvim-8dkr
title: Freeze a simulated Neovim or suspend the machine in a seeded run
status: draft
type: task
priority: normal
created_at: 2026-11-22T20:51:54Z
updated_at: 2026-11-22T22:14:35Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-6ttv
    - quickfix-review-nvim-ypnq
---

## Review

**Decision: Let a test freeze any simulated Neovim, or suspend the machine, then check two Neovims never wrote at once and no comment was lost.**

- Process stalls: a stopped process (Ctrl-Z, a debugger), and a laptop suspend that freezes every process at once.
- Tests only: you see no change in use.
- A Neovim frozen while writing comments is never overridden, by design [E1][E5]: other Neovims fail to add a comment, with `Timed out waiting for the lock` [E2], until it resumes.

| Situation | What you'll see |
|---|---|
| A freeze test finds two Neovims writing at once, or a comment lost or changed | `frozen store: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the freezes among them, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** power loss, quickfix-review-nvim-djkn; timed waits, quickfix-review-nvim-6ttv; the stepping wall clock, quickfix-review-nvim-ypnq; the mkdir-only lock fallback, not planned.

**My choices, unconfirmed:** the property is `frozen store`, in `test/test_sim_freeze.lua`; freezes last a seeded time up to 3 s (past the lock's 1 s wait), suspends up to 60 s (past the 10 s after which a crashed Neovim's lock is broken).

**Background.** `test/sim_fs.lua` already kills an actor (`S.kill`); after quickfix-review-nvim-6ttv and quickfix-review-nvim-ypnq it has timed waits, a wall clock that stamps file times and a monotonic one. In the simulator a store meets the mkdir lock only while holding the flock [E1], and a flock stays held until its holder unlocks or closes it [E5]. Lock waits run to a deadline on `hrtime` [E2], which production reads from `uv.hrtime` [E3].

## The edit

### Commit 1: Freeze a store in the simulator

A freeze is the kernel stopping a process: `S.freeze(name, ms)` stops an actor either before its pending call or right after that call's result, before it returns to the caller (seeded), until the monotonic clock passes its thaw time; the call happens whole either way (Rule F1). Its pid stays alive and its descriptions and flocks stay. A frozen actor counts as asleep until its thaw time, in the idle jump and under `S.only`, as quickfix-review-nvim-6ttv treats an actor asleep.

`S.suspend(ms)` is a machine suspend: a forward step of the wall clock by `ms` (quickfix-review-nvim-ypnq's `S.step`), leaving the monotonic clock, wake times and thaw times as they are, so an actor frozen before it stays frozen after it (Rule F2) [E6].

### Commit 2: Check the review across a freeze

`frozen store`, in `test/test_sim_freeze.lua`, runs two stores with distinct pids, seeded adds and syncs and a low `segment_max_bytes`, and freezes one at a seeded fs call, inside or outside the locks, or suspends the machine. A wrapper on `lock.with_lock` counts the stores inside the locked function, which must never exceed one; after the run and a final sync of each store, each store's comments equal `gen.oracle` of the final segments copied out of the simulator, as `test_sim_kill.lua`'s `oracle` does [E4], and include every add that returned success.

## Why it holds

**Property.** A frozen Neovim resumes exactly where it stopped, so the checks judge the plugin's handling of a stall, not the simulator's.

- **Rule F1, a stall falls between calls.** A stopped process stops on its way back to user space, after a call returns or before the next, so each fs call happens whole; only the clocks move meanwhile.
- **Rule F2, suspend moves only the wall clock.** The monotonic clock does not count a suspend [E6], so lock deadlines and every freeze resume where they were [E2], while a lock directory's age, read on the wall clock, has jumped [E1].

**Not covered:** a stall inside the plugin's own code between two reads that make no fs call.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_freeze.lua test/test_sim_kill.lua test/test_sim_writer.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) A store frozen after taking both locks → another store's adds during the freeze end `Timed out waiting for the lock <loc.flock>`, the frozen one's lock directory and pid stay, and once it thaws its pending call happens and it releases. A store frozen 2 s right after its flock returned EWOULDBLOCK, the holder releasing meanwhile → it times out with the lock free. A suspend of 60 s → `time()` moves 60 s, `hrtime` and a frozen actor's thaw time do not.
- [ ] (commit 2) Over the default seeds, freezes land under both locks, mid-append, between a segment's link and its temp's removal, during a seal and between a sync's read and its next step; never two stores inside the locked function; every store's comments equal `gen.oracle` of the final segments and include every acknowledged add; one seed run twice → the same trace.
- [ ] (commit 2) A lock with no pid left by a store killed before its pid write, 5 s old: a suspend of 10 s → the first taker after it breaks it at once; a suspend of 2 s → the taker times out [E1].

### Manual

- [ ] (commit 2) Let a freeze release the frozen actor's flocks, as a kill does. The one-store-inside check fails.

## Other steps

- [ ] (commit 1) Put the property and the rules in a comment where the simulator freezes an actor.

## Do not

- Do not let a thawing actor's pending call fail or tear: a stopped process completes its call, and a torn one tests a kill, not a stall (Rule F1).
- Do not advance the monotonic clock during a suspend: deadlines would expire on wake, which a real machine's do not (Rule F2).

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/lock.lua` `with_lock` takes the mkdir lock inside `with_flock` on the flock backend (LuaJIT on Linux), falling back only when flock fails with anything but contention, which `test/sim_fs.lua` `fs.flock` never does; `stale` never judges a lock naming another live pid stale, and judges one with no pid by the wall clock against its directory's mtime, stale past `STALE_SECONDS` (10).

**E2.** `lua/quickfix-review/store/lock.lua` `with_flock` and `with_mkdir` wait for the lock until a deadline `WAIT_MS` (1000) ahead on the store's `hrtime`, then return `Timed out waiting for the lock <path>`.

**E3.** `lua/quickfix-review/store/state.lua`: the default store's `hrtime` is `uv.hrtime()`, its `time` `os.time()`.

**E4.** `test/gen_journal.lua` `oracle` reads a directory on the real disk and folds only complete lines that decode to an object with a string op.

**E5.** `test/sim_fs.lua` `fs.flock` releases a flock only on `LOCK_UN` from its holder or when the holder's description is closed.

### Outside

**E6.** clock_gettime(2) (man-pages, read 2026-11-22): CLOCK_REALTIME measures wall-clock time; CLOCK_MONOTONIC does not count time the system is suspended and never goes backwards.
