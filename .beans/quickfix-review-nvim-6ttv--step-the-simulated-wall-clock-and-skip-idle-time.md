---
# quickfix-review-nvim-6ttv
title: Wait on the simulated clock and skip idle time
status: todo
type: task
priority: normal
created_at: 2026-11-22T20:51:54Z
updated_at: 2026-11-22T22:14:34Z
parent: quickfix-review-nvim-dl1m
---

## Review

**Decision: A simulated Neovim that waits sleeps until its wake time, and idle time is skipped, so waiting stores share one passage of time.**

- Discrete-event time: when no simulated Neovim still running can go on without time passing, the clock jumps to the earliest wake time.
- Fixes today's double count: two stores waiting 10 ms at once advance the clock 20 ms.
- Tests only: you see no change in use.

| Situation | What you'll see |
|---|---|
| A simulated property fails with timed waits | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** a wall clock that steps, quickfix-review-nvim-ypnq; frozen processes and machine suspend, quickfix-review-nvim-8dkr; power loss, quickfix-review-nvim-djkn.

**My choices, unconfirmed:** none.

**Background.** `test/sim_fs.lua` has one clock, `S.now_ns`, from which `S.new_store` derives `hrtime`, `gettimeofday` and `time`; a store's `wait(ms)` adds `ms` to it itself, then yields [E1]. The store waits only in its two lock loops, each to a 1 s deadline on `hrtime` [E2].

## The edit

### Commit 1: Wait on the simulated clock

A wait becomes a timer: `wait(ms)` puts its actor asleep until `S.now_ns` reaches now plus `ms`, without moving the clock; the scheduler never resumes an actor asleep. The tests' loops that yield until another actor changes something yield through a new `S.spin()`, which counts as idle until another actor makes a call; a bare `coroutine.yield()` stays runnable. When every live actor is asleep or idle, the scheduler moves the clock to the earliest wake time and wakes those due (Rule W1). An `S.only` actor asleep is such a moment too: the clock jumps to its wake time and `S.only` stays [E3]. A killed actor is not live. Coverage counts may move.

## Why it holds

**Property.** Time passes for every simulated Neovim at once, as on a machine.

- **Rule W1, one shared passage of time.** Only stamps (1 µs each) and the idle jump move the clock, never an actor asleep, so two stores waiting together wait one span, and a lock's 1 s deadline [E2] covers time the other actors also had.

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
- [ ] (commit 1) Over the default seeds every store property still passes, and one seed run twice → the same trace.

### Manual

- [ ] (commit 1) Let `wait` add its own `ms` to the clock again. The two-waiters check fails.

## Other steps

- [ ] (commit 1) Put the property and the rule in a comment by the scheduler.

## Do not

- Do not resume an actor asleep to let it see the time: its wait would return early (Rule W1).
- Do not treat every bare yield as idle: the tests' editors yield once between steps and must still be picked (Rule W1).
- Do not drop an asleep `S.only` actor from the pick: the scheduler then clears `S.only` and lets others into an attempt meant to run alone [E3].

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `S.new_store`: `hrtime` returns `S.now_ns`; `gettimeofday` and `time` are 1700000000 s plus it; `wait(ms)` adds `ms` to `S.now_ns`, then yields.

**E2.** `lua/quickfix-review/store/lock.lua` `with_flock` and `with_mkdir` set a deadline `WAIT_MS` (1000) ahead on the store's `hrtime`, give up past it, and are the only callers of the store's `wait`.

**E3.** `test/sim_fs.lua` `S.run` clears `S.only` when the actor it names cannot be resumed.
