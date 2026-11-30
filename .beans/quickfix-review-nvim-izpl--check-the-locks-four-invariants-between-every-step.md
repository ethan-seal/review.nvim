---
# quickfix-review-nvim-izpl
title: Check the lock's four invariants between every step of every seeded run
status: draft
type: feature
created_at: 2026-11-29T21:48:17Z
updated_at: 2026-11-29T21:48:17Z
parent: quickfix-review-nvim-7rxr
blocked_by:
    - quickfix-review-nvim-b9m6
---

## Review

**Decision: Every seeded run that takes the review's lock checks four things about it between every step: one holder, both locks held, a whole pid file, and no wait past its deadline.**
- Each holds in one or two runs today, or only for the first attempt made alone after a crash [E1][E2].
- Applies to every run that takes the lock: the kill (crash), power-loss, freeze, descriptor-limit, lock-file, two-writer and journal runs. The two-writer and journal runs check none of it today [E5].
- Tests only; nothing in the plugin changes. Seeds keep their steps.

| Situation | What you'll see |
|---|---|
| Two live Neovims are in the locked function | `<a> and <b> are both in the locked function` |
| One in it lacks the flock or the lock folder's pid | `<name> is in the locked function, but the lock holds <pid file>`, or `... but the flock is held by <owner or nobody>` |
| The lock folder has no whole pid file, or its pid file changed | `the lock folder holds <pid file>, not a pid line`, or `the lock folder's pid file changed from <a> to <b>` |
| An attempt waited past its deadline | `<name> waited <s> s for the flock`, or `<name> waited <s> s for the lock folder` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the between-step check seam (epic quickfix-review-nvim-7rxr); the observer of lock attempts keyed by process, which this uses (quickfix-review-nvim-b9m6); adopt's two locks, which its run still wraps itself; the release's own pid read retry, which no check bounds.

**My choices, unconfirmed:** the messages above; a margin of 50 ms on each deadline; the second wait allowed its 500 ms pid-read retry on top of its second; a freeze of the waiter during an attempt exempts that attempt, a clock step or suspend does not; the exemptions of the lock folder, below.

**Terms:** *attempt*: one outermost lock call of a Neovim, from the call to its return. Code: the `before` and `after` hooks of `check.observe_locks`.

**Background.** The lock is the flock, then inside it the lock folder, each waited on for its own 1 s [E3]. Only two runs report two Neovims in the locked function, only the descriptor-limit run checks the pid half [E6], and only the first lone attempt after a crash or reboot is timed [E2]. A between-step check reads the disk with every Neovim parked, so a state held for one pick is seen.

## The edit

Each check is a function in `test/sim_check.lua`, registered with `S.observe` by `check.observe_locks`, whose undo unregisters it. Every property that calls `observe_locks` gets all four; the two-writer and journal runs now call it, with `inside` and `in_fn` in their `ctx`. A process is an actor table; one with `killed` set counts as absent.

### Commit 1: Report two Neovims in the locked function in every run

Each step, more than one live process in `ctx.in_fn` raises the table's first message, names sorted. `opts.report_overlap` and the report at entry leave `observe_locks`; the lines that raise `ctx.violation` in the freeze and descriptor-limit runs go.

### Commit 2: A Neovim in the locked function holds both locks

Each live process in `ctx.in_fn` needs the lock folder's `pid` file to be exactly its pid and a newline, and `S.locks` for the flock file's inode to be a descriptor its actor opened. The pid comes from the `before` hook's store. The descriptor-limit run's per-step loop of the same pid check goes [E6].

### Commit 3: A published lock folder holds a whole pid file

Each step, a folder at the lock path needs a pid file of exactly digits and a newline, and one whose pid file was whole at an earlier step may lose it (a release between its unlink and rmdir, or a kill there) but never change it. Exempt, by inode, any folder there at the first step, and any there at the first step after the monotonic clock reads less than before (a power cut): the runs plant one [E7], and a cut may keep a rename without the pid file's bytes, which `lock.lua` never fsyncs [E8].

### Commit 4: Every lock wait ends in time

The `before` hook stamps the attempt. Each step a live attempt not yet in the function fails when it has not owned the flock after 1 s and 50 ms, or has owned it without entering after 1.5 s and 50 ms. A process seen frozen (`thaw` or `freeze_after` set) during the attempt is dropped from it. Times are `S.now_ns`.

## Why it holds

**Property.** No check fails on a correct lock, and each fails when its invariant breaks.

- **Rule X1, between picks only.** Each fs call is one pick, so a folder is published whole by one rename, and a release's unlink and rmdir are two states, the second legitimate only after a whole one [E3].
- **Rule X2, the gone and the stopped stay out.** A killed process leaves every check; a frozen waiter's attempt is not timed, because its thaw time is on the monotonic clock [E4].
- **Rule X3, a leftover is a folder, not a time.** Exemptions are by inode, so a folder published later is held to a whole pid file.

**Not covered:** a lock folder removed under a holder that has left its function.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_lock_checks.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Two processes in the function raise at the next step; one killed inside it does not count; the two-writer and journal runs have it.
- [ ] (commit 2) A process in the function with no flock, or a lock folder naming another pid, raises; with both held it does not.
- [ ] (commit 3) A folder published empty raises; a folder planted before the run, and one a power cut left empty, do not; a pid file removed after being whole does not; one rewritten does.
- [ ] (commit 4) A waiter past either bound raises; one frozen in the attempt does not; a clock step back of an hour and a suspend in the attempt still raise when it overruns.
- [ ] (commits 2, 3, 4) Over the default seeds, each run's step counters for a process in the function, a folder at the lock path and an attempt in a wait are above 0, and the freeze run's drop counter too.

### Manual

- [ ] Break `lock.lua` four ways, once each: run the function without the flock; mkdir the lock path and write the pid after; compare the deadline on the wall clock; skip the mkdir lock's deadline. The property tests fail on the matching message. A test cannot break the plugin.

### Code review

- Each rule holds in the finished code.
- `rg -l 'observe_locks' test/test_sim_writer.lua test/test_sim_journal.lua` → prints two lines

## Other steps

- [ ] (commits 1-4) State the property and rules X1 to X3 in a comment by the checks in `test/sim_check.lua`.

## Do not

- Do not exempt a folder by time or by run: a planted leftover and a cut's leftover are exempt by inode, so a later folder is still checked (Rule X3).
- Do not count a killed process or time a frozen waiter's attempt (Rule X2).
- Do not read a deadline off the wall clock: `S.now_ns` only.

---

## Evidence

### Code

**E1.** `test_sim_freeze.lua` and `test_sim_fds.lua` report two Neovims in the locked function, through `check.track_locked`; no other run does.

**E2.** `sim_check.lua` `check_attempt` times an attempt against `WAIT_NS`, only the first made alone after a crash or reboot.

**E3.** `lock.lua` `with_lock` takes the flock, then the lock folder, each with its own `WAIT_MS` deadline; a pid read that fails after a rename is retried 500 ms; a release unlinks the pid file, then removes the folder, in two fs calls; a lock is published by renaming a private folder holding the pid line onto the lock path.

**E4.** `sim_fs.lua` `S.freeze` sets `thaw` or `freeze_after`; `S.suspend` and `S.step` move the wall clock only; `S.power_loss` resets the monotonic clock to 0 and keeps each folder's inode; a descriptor's owner is the actor that opened it.

### Lists

**E5.** The two-writer and journal runs never wrap the lock: `rg -c 'with_lock' test/test_sim_writer.lua test/test_sim_journal.lua` → exit 1

**E6.** `test_sim_fds.lua` checks the lock's pid every step: `rg -c 'is in the locked function, but the lock holds' test/test_sim_fds.lua` → prints `1`, after prints `0`

**E7.** `test_sim_fds.lua` plants a lock folder before the run: `rg -c 'S.mkdirs\(LOC.lock\)' test/test_sim_fds.lua` → prints `1`

**E8.** `lock.lua` never fsyncs: `rg -c 'fsync' lua/review/store/lock.lua` → exit 1
