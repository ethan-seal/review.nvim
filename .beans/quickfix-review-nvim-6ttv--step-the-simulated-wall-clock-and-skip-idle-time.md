---
# quickfix-review-nvim-6ttv
title: Step the simulated wall clock and skip idle time
status: todo
type: task
priority: normal
created_at: 2026-11-22T20:51:54Z
updated_at: 2026-11-22T21:02:47Z
---

## Review

**Decision: The simulator's wall clock can step back or forward; its timeout clock never jumps, and idle time is skipped.**

- Clock jumps: an NTP step, a manual date change or a leap second moves the wall clock; the timeout clock only moves forward.
- Idle time is skipped: a simulated Neovim that waits sleeps until its time is up, and when all the ones still running are asleep, the clock jumps to the earliest wake-up.
- Tests only: you see no change in use.

| Situation | What you'll see |
|---|---|
| A simulated property fails in a run with clock steps | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the clock steps among them, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** frozen processes and machine suspend, quickfix-review-nvim-8dkr; power loss, quickfix-review-nvim-djkn.

**My choices, unconfirmed:** steps of a seeded size up to 30 s either way, up to three a run; every store property runs with them.

**Terms:** asleep: an actor in a timed wait, distinct from parked (yielded at an fs call). Code: the wake time `wait` records.

**Background.** `test/sim_fs.lua` has one clock, `S.now_ns`, from which `S.new_store` derives `hrtime`, `gettimeofday` and `time`; a store's `wait(ms)` adds `ms` to it itself, then yields [E1]. Production reads `hrtime` for the lock's deadlines, the sync debounce and `location.resolve`'s retry window, and the wall clock for lock age, event times and `created_at` [E2][E3][E4]; a kernel stamps file times from the wall clock.

## The edit

### Commit 1: Wait on the simulated clock

A wait becomes a timer: `wait(ms)` puts its actor asleep until `hrtime` reaches now plus `ms`, without moving the clock. The scheduler never picks an actor asleep. When no live actor can go on without time passing (each is asleep, or spinning on a bare `coroutine.yield()` as the tests' busy loops do), it moves the clock to the earliest wake time and wakes those due (Rule C1). An `S.only` actor asleep is such a moment too: the clock jumps to its wake time and no other actor runs. A killed actor is not live. Coverage counts may move.

### Commit 2: Step the wall clock

The wall clock is the monotonic one plus an offset; `S.step(ms)` moves the offset back or forward between two scheduler picks, recorded in the trace. `time`, `gettimeofday` and every file stamp read the wall clock; `hrtime` and wake times read the monotonic one (Rule C2). No file stamp is handed out twice: one equal to any given before moves on to the next unused nanosecond (Not covered). Test code that measures a lock's age (`test_sim_kill.lua`'s attempt checks) reads the wall clock. Every store property places seeded steps.

## Why it holds

**Property.** A simulated run sees the clocks a machine gives: the wall clock jumps, the monotonic one does not, and time passes for everyone at once.

- **Rule C1, one shared passage of time.** Only stamping fs calls (1 µs each) and the idle jump move the clock, never a waiter, so two stores waiting together wait one span, and a lock's 1 s deadline [E2] covers time the other actors also had.
- **Rule C2, two clocks.** Every deadline reads the monotonic clock [E2] and every wall read is an age or a value [E3][E4], so a step changes ages and stamps but never fires a deadline early or late.

**Not covered:** a file stamp handed out twice (a step back onto an earlier stamp, or coarse kernel timestamps): a same-size, same-inode rewrite then keeps its stat identity, which the reader does not detect either [E5].

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_writer.lua test/test_sim_journal.lua test/test_sim_kill.lua test/test_sim_reader.lua test/test_sim_lock.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) Two stores both waiting 10 ms with nothing else runnable → the clock moves 10 ms, not 20, and both wake. A store asleep while the other works → it wakes only once the clock reaches its wake time. A test actor spinning while the only other is asleep → the clock jumps and the run ends. An `S.only` actor asleep → the clock jumps to its wake time, no other actor resumed.
- [ ] (commit 2) A step back or forward → `time()` and `gettimeofday` move by it, `hrtime` does not; three steps back over one microsecond → every later stamp differs from every earlier one.
- [ ] (commit 2) A killed store's lock with no pid, 12 s old: a forward step → the next taker breaks it at once; a 5 s step back first → the taker times out with `Timed out waiting for the lock <loc.lock>` [E3].
- [ ] (commit 2) Over the default seeds, every store property sees steps both ways, inside a lock wait and between a write and a sync; one seed run twice → the same trace.

### Manual

- [ ] (commit 1) Let `wait` add its own `ms` to the clock again. The two-waiters check fails.

## Other steps

- [ ] (commit 2) Put the property and the rules in a comment by the simulated clocks, and fix `S.kill`'s comment, whose "one clock" becomes two.

## Do not

- Do not derive `hrtime` from the wall clock: a step would then fire lock deadlines early or never (Rule C2).
- Do not resume an actor asleep to let it see the time: its wait would return early (Rule C1).
- Do not drop an asleep `S.only` actor from the pick: the scheduler then clears `S.only` and lets others into an attempt meant to run alone.

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `S.new_store`: `hrtime` returns `S.now_ns`; `gettimeofday` and `time` are 1700000000 s plus it; `wait(ms)` adds `ms` to `S.now_ns`, then yields.

**E2.** `lua/quickfix-review/store/lock.lua` `with_flock` and `with_mkdir` set a deadline `WAIT_MS` (1000) ahead on the store's `hrtime` and give up past it; `lua/quickfix-review/store/sync.lua` debounces and `lua/quickfix-review/store/location.lua` `resolve` retries on `hrtime`.

**E3.** `lua/quickfix-review/store/lock.lua` `stale` judges a lock with no pid by the store's `time()` minus its directory's `mtime.sec`, against `STALE_SECONDS` (10).

**E4.** `lua/quickfix-review/log.lua` `event` stamps `ts` from the store's `gettimeofday`; `lua/quickfix-review/store/record.lua` `normalize` falls back to the store's `time()` for `created_at`.

**E5.** `lua/quickfix-review/store/reader.lua` `sealed_changed` does not cover a rewrite that leaves every stat field equal.
