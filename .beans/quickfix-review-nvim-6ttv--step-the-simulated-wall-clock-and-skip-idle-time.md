---
# quickfix-review-nvim-6ttv
title: Step the simulated wall clock and skip idle time
status: todo
type: task
priority: normal
created_at: 2026-11-22T20:51:54Z
updated_at: 2026-11-22T21:17:58Z
---

## Review

**Decision: The simulator's wall clock can step back or forward; its monotonic clock never jumps, and idle time is skipped.**

- Clock jumps: an NTP step, a manual date change or a leap second moves the wall clock; the monotonic clock only moves forward.
- Idle time is skipped: a simulated Neovim that waits sleeps until its wake time, and when none still running can go on without time passing, the clock jumps to the earliest wake time.
- Tests only: you see no change in use.

| Situation | What you'll see |
|---|---|
| A simulated property fails in a run with clock steps | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the clock steps among them, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** frozen processes and machine suspend, quickfix-review-nvim-8dkr; power loss, quickfix-review-nvim-djkn.

**My choices, unconfirmed:** steps of a seeded size up to 30 s either way, up to three a run; every store property runs with them; simulated file times are stamped from the wall clock.

**Background.** `test/sim_fs.lua` has one clock, `S.now_ns`, from which `S.new_store` derives `hrtime`, `gettimeofday` and `time`; a store's `wait(ms)` adds `ms` to it itself, then yields [E1]. The store's deadlines read `hrtime`, and it reads the wall clock for ages and timestamps [E2][E3][E4].

## The edit

### Commit 1: Wait on the simulated clock

A wait becomes a timer: `wait(ms)` puts its actor asleep until the monotonic clock reaches now plus `ms`, without moving the clock; the scheduler never resumes an actor asleep. The tests' loops that yield until another actor changes something yield through a new `S.spin()`, which counts as idle until another actor makes a call; a bare `coroutine.yield()` stays runnable. When every live actor is asleep or idle, the scheduler moves the clock to the earliest wake time and wakes those due (Rule C1). An `S.only` actor asleep is such a moment too: the clock jumps to its wake time and `S.only` stays [E6]. A killed actor is not live. Coverage counts may move.

### Commit 2: Read the simulated wall clock from one place

One wall-clock reader, the monotonic clock plus the 1700000000 s epoch, feeds `tick`'s stamps, `time`, `gettimeofday` and the lock-age arithmetic in `test_sim_kill.lua`'s attempt checks. No behaviour change: every stamp, time and trace stays the same for every seed.

### Commit 3: Step the wall clock

The wall-clock reader adds an offset; `S.step(ms)` moves it back or forward between two scheduler picks, recorded in the trace. `hrtime` and wake times keep reading the monotonic clock (Rule C2). No file stamp is handed out twice, whether from an fs call, `S.bind`, `S.mkdirs` or a test's `S.tick`: one equal to any given before moves on to the next unused nanosecond (Not covered) [E5]. Every store property places seeded steps.

## Why it holds

**Property.** A simulated run sees the clocks a machine gives: the wall clock jumps, the monotonic one does not, and time passes for everyone at once.

- **Rule C1, one shared passage of time.** Only stamps (1 µs each) and the idle jump move the clock, never an actor asleep, so two stores waiting together wait one span; the store waits only in its lock loops, each to a 1 s deadline [E2].
- **Rule C2, two clocks.** Every deadline the store sets reads `hrtime` [E2] and every wall-clock read it makes is an age or a timestamp [E3][E4], so a step changes ages and stamps but never fires a deadline early or late.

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

- [ ] (commit 1) Two stores both waiting 10 ms with nothing else runnable → the clock moves 10 ms, not 20, and both wake. A store asleep while the other works → it wakes only once the clock reaches its wake time. An actor in `S.spin()` while the only other is asleep → the clock jumps and the run ends. An `S.only` actor asleep → the clock jumps to its wake time, no other actor resumed.
- [ ] (commit 3) A step back or forward → `time()` and `gettimeofday` move by it, `hrtime` does not; three steps back over one microsecond → every later stamp differs from every earlier one.
- [ ] (commit 3) A killed store's lock with no pid: 5 s old and a 10 s step forward → the next taker breaks it at once, where it would time out without the step; 12 s old and a 5 s step back → the taker times out with `Timed out waiting for the lock <loc.lock>`, where it would break it without the step [E3].
- [ ] (commit 3) Over the default seeds, every store property sees steps both ways, inside a lock wait and between a write and a sync; one seed run twice → the same trace.

### Manual

- [ ] (commit 1) Let `wait` add its own `ms` to the clock again. The two-waiters check fails.

## Other steps

- [ ] (commit 3) Put the property and the rules in a comment by the simulated clocks, and fix `S.kill`'s comment, whose "one clock" becomes two.

## Do not

- Do not derive `hrtime` from the wall clock: a step would then fire lock deadlines early or never (Rule C2).
- Do not resume an actor asleep to let it see the time: its wait would return early (Rule C1).
- Do not treat every bare yield as idle: the tests' editors yield once between steps and must still be picked (Rule C1).

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `S.new_store`: `hrtime` returns `S.now_ns`; `gettimeofday` and `time` are 1700000000 s plus it; `wait(ms)` adds `ms` to `S.now_ns`, then yields.

**E2.** `lua/quickfix-review/store/lock.lua` `with_flock` and `with_mkdir` set a deadline `WAIT_MS` (1000) ahead on the store's `hrtime`, give up past it, and are the only callers of the store's `wait`; `lua/quickfix-review/store/sync.lua` debounces and `lua/quickfix-review/store/location.lua` `resolve` retries on `hrtime`.

**E3.** `lua/quickfix-review/store/lock.lua` `stale` judges a lock with no pid by the store's `time()` minus its directory's `mtime.sec`, against `STALE_SECONDS` (10).

**E4.** `lua/quickfix-review/log.lua` `event` stamps `ts` from the store's `gettimeofday`; `lua/quickfix-review/store/record.lua` `normalize` falls back to the store's `time()` for `created_at`; `lua/quickfix-review/store/maintenance.lua` `sweep_tmp` ages temps by it.

**E5.** `lua/quickfix-review/store/reader.lua` `sealed_changed` does not cover a rewrite that leaves every stat field equal; `lua/quickfix-review/file.lua` `id` compares mtime and ctime to the nanosecond.

**E6.** `test/sim_fs.lua` `S.run` clears `S.only` when the actor it names cannot be resumed.
