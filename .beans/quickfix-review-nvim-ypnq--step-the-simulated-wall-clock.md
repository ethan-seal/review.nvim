---
# quickfix-review-nvim-ypnq
title: Step the simulated wall clock
status: draft
type: task
priority: normal
created_at: 2026-11-22T21:45:59Z
updated_at: 2026-11-22T22:14:34Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-6ttv
    - quickfix-review-nvim-kjcc
---

## Review

**Decision: The simulator's wall clock can step back or forward like a real one; the clock that times lock waits never jumps.**

- Clock jumps: an NTP step, a manual date change, a leap second, or a clock corrected long after boot.
- Tests only: you see no change in use.
- Every simulated store test runs with clock jumps chosen by its seed; file times, log timestamps and comments' creation times follow the wall clock; how long a wait for the lock lasts before `Timed out waiting for the lock` does not.

| Situation | What you'll see |
|---|---|
| A simulated store test fails in a run with clock jumps | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the clock jumps among them, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** timed waits and idle skipping, quickfix-review-nvim-6ttv; breaking a lock whose time lies ahead of the clock, quickfix-review-nvim-kjcc; frozen processes and machine suspend, quickfix-review-nvim-8dkr.

**My choices, unconfirmed:** up to three steps a run, each up to 30 s either way, and in one run in four one step back of an hour; simulated file times are stamped from the wall clock.

**Background.** `test/sim_fs.lua` works the wall clock out separately in `tick`, `gettimeofday` and `time`, all as 1700000000 s plus `S.now_ns`, and `test_sim_kill.lua`'s attempt checks do the same for lock ages, reading them at the attempt's start and end only [E1]. The store's deadlines read `hrtime`, and the wall-clock reads the simulated stores make are ages and timestamps [E2][E3][E4]. After quickfix-review-nvim-6ttv, waits sleep to a wake time on `S.now_ns`.

## The edit

### Commit 1: Read the simulated wall clock from one place

One wall-clock reader, the monotonic clock plus the 1700000000 s epoch, feeds `tick`'s stamps, `time`, `gettimeofday` and the lock-age arithmetic in `test_sim_kill.lua`'s attempt checks. No behaviour change: every stamp, time and trace stays the same for every seed.

### Commit 2: Step the wall clock

The wall-clock reader adds an offset; `S.step(ms)` moves it back or forward between two scheduler picks, including while an actor runs alone under `S.only`, recorded in the trace. `hrtime`, wake times and the checks' own elapsed-time and ordering reads (`check_attempt`'s start and end, `test_sim_journal.lua`'s `born` and `lock_at`) keep reading the monotonic clock (Rule C1). `tick` still advances the monotonic clock 1 µs; only the stamp it returns moves on to the next unused nanosecond when it equals one given before, from an fs call, `S.bind`, `S.mkdirs` or a test's `S.tick` (Rule C3). `test_sim_kill.lua`'s attempt check records the lock's wall-clock age at every pick during the attempt and judges by quickfix-review-nvim-kjcc's two-sided rule (Rule C2). Every store property places seeded steps.

## Why it holds

**Property.** A simulated run sees the clocks a machine gives, but one repeated stamp: the wall clock jumps, the monotonic one does not, and the checks judge the store by the ages it could have seen.

- **Rule C1, one reader per clock.** Every simulated wall-clock read (stamps, `time`, `gettimeofday`, the checks' ages) goes through the one reader that adds the offset; `hrtime`, wake times and the checks' elapsed times and orderings read the monotonic clock alone. No store deadline reads the wall clock [E2], so a step never fires one early or late.
- **Rule C2, the check sees every age.** A timeout is expected only if the age was within `STALE_SECONDS` either way at every pick of the attempt, a success only if it was beyond at every pick, and either otherwise, since a step out and back between two of the store's age checks goes unseen [E3].
- **Rule C3, no stamp twice.** The reader assumes a rewrite changes size, inode or ctime [E5]; a step back could hand a same-size rewrite an earlier ctime, so the simulator never repeats a stamp.

**Not covered:** a file stamp handed out twice (a step back onto an earlier stamp, or coarse kernel timestamps), with which a same-size, same-inode rewrite can keep its stat identity, which the reader does not detect either [E5].

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_writer.lua test/test_sim_journal.lua test/test_sim_kill.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 2) A step back or forward → `time()` and `gettimeofday` move by it, `hrtime` does not; three steps back over one microsecond → every later stamp differs from every earlier one.
- [ ] (commit 2) A killed store's lock with no pid: 5 s old and a 10 s step forward → the next taker breaks it at once, where it would time out without the step; 12 s old and a 5 s step back → the taker times out with `Timed out waiting for the lock <loc.lock>`, where it would break it without the step [E3]; an hour's step back → the next taker breaks it at once (quickfix-review-nvim-kjcc's rule).
- [ ] (commit 2) Over the default seeds, every store property sees steps both ways, inside a lock wait and between a write and a sync, and an hour back; one seed run twice → the same trace.

### Manual

- [ ] (commit 2) Let `hrtime` read the wall clock. A step back inside a lock wait makes the deadline check fail.

## Other steps

- [ ] (commit 2) Put the property and the rules in a comment by the simulated clocks, and fix the "one clock" in `sim_fs.lua`'s header and in `S.kill`'s comment.

## Do not

- Do not derive `hrtime` from the wall clock: a step would then fire lock deadlines early or never (Rule C1).
- Do not judge an attempt by its start and end ages alone: a step inside it makes them disagree with what the store saw (Rule C2).

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `tick` stamps 1700000000 s plus `S.now_ns`, and `S.new_store`'s `gettimeofday` and `time` return the same; `test/test_sim_kill.lua`'s `check_attempt` computes a lock's age from it at the attempt's start and end.

**E2.** `lua/quickfix-review/store/lock.lua` `with_flock` and `with_mkdir` set a deadline `WAIT_MS` (1000) ahead on the store's `hrtime`; `lua/quickfix-review/store/sync.lua` debounces and `lua/quickfix-review/store/location.lua` `resolve` retries on `hrtime`; no store deadline reads `time` or `gettimeofday`.

**E3.** `lua/quickfix-review/store/lock.lua` `stale` judges a lock with no pid by the store's `time()` against its directory's `mtime.sec`, with `STALE_SECONDS` (10), whenever `with_mkdir`'s `take` finds the lock directory busy.

**E4.** `lua/quickfix-review/log.lua` `event` stamps `ts` from the store's `gettimeofday`; `lua/quickfix-review/store/record.lua` `normalize` falls back to the store's `time()` for `created_at`.

**E5.** `lua/quickfix-review/store/reader.lua` assumes a rewrite of a sealed segment changes its size, inode or ctime, and `sealed_changed` does not cover a rewrite that leaves every stat field equal; `lua/quickfix-review/file.lua` `id` is device, inode, size, and mtime and ctime to the nanosecond.
