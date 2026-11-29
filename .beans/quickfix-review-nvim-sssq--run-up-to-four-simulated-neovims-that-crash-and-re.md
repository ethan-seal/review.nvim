---
# quickfix-review-nvim-sssq
title: Run up to four simulated Neovims that crash and restart at any call
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:44:11Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-b9m6
---

## Review

**Decision: A seeded test run starts two to four Neovims, crashes any at any file operation, and restarts it later, repeatedly.**
- The seed decides at every file operation (open, write, rename, delete) whether a Neovim crashes there; no hand-picked list aims it.
- A file write under way when its Neovim dies lands none, part or all of its bytes, a third of the time each.
- Tests only: the plugin does not change. The new test `crash` (`test/test_sim_crash.lua`) replaces the old kill test in `test/test_sim_kill.lua`.

| Situation | What you'll see |
|---|---|
| A crash run finds the review wrong | `crash: failed on seed <n> (QFR_SEED=<n> replays it)`, the steps that ran with each crash and restart, then the check that failed |
| The default seeds never reach one of the required crash points or outcomes | `crash: the default seeds never reached: <names>` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** other faults in the same run, quickfix-review-nvim-5imt; more seeds and long runs, quickfix-review-nvim-91zq; the shared checks and lock observer it uses, quickfix-review-nvim-b9m6.

**My choices, unconfirmed:**
- Each seed draws two to four Neovims.
- Each run draws a crash chance per step (`S.picks`) for each live Neovim: 1 in 1000, 1 in 200 or 1 in 50.
- A crashed Neovim restarts after 0 to 200 steps. One restart in four reuses the dead pid; the others get a new one.
- The required list is the old run's crash points, plus: two, three and four Neovims; a Neovim crashed twice; and a restart on the dead pid.

**Background.** `S.kill` ends an actor for good [E1]. The killed-store run kills one of two stores once, at a call of a kind drawn from `TARGETS` or once it is done; then a store C adds until it takes the lock [E2]. A write in flight lands a uniform 0 to n of its n bytes, so none and all come up once in n + 1 [E3]. Its runs take 1610 steps at the median [E4].

## The edit

### Commit 1: Start a killed Neovim again in the simulator

A simulated Neovim becomes a slot that starts, dies and starts again. Each start is a new process with an empty store over the same files.
- `S.start(name, pid, fn)` starts the slot: a new store on `pid`, random bytes from a generator seeded from the run's seed, the slot and the start's number, and a new coroutine running `fn`. It also gets a new actor table, so no wait, freeze or idle state carries over.
- `S.run` keeps the list it runs in `S`, so a start during a run joins it, replacing the dead entry. `S.start` refuses a slot that is still alive.
- `S.kill(name, bytes)` keeps its meaning. Its default for `bytes` becomes none, a seeded part, or all, a third each; a one-byte write lands none or all.
- The trace names each start and its pid.

### Commit 2: Crash and restart Neovims at any call in a seeded run

`crash` runs the slots the seed draws, each taking seeded adds, syncs and snapshot reads, with the old run's wall-clock steps (`S.plan_clock`, and a step inside one attempt alone in two). Before each step, each live slot crashes with the run's chance; a crashed slot restarts with steps of its own.
- **Per crash**, with quickfix-review-nvim-b9m6's shared checks: the crashed append, torn temps and markers; the first lock attempt made alone afterwards through `check_attempt`; the kinds of call it landed on.
- **The ending** (Rule R2): every dead slot restarts; each slot adds alone until it takes the lock, `check_attempt` on each, a timeout on a live pid letting that pid's slot go next. Then every slot syncs and must equal the oracle, holding every acknowledged add, with the lock free.

### Commit 3: Remove the killed-store run

The killed-store property, its run, `TARGETS`, `COVERAGE` and its same-seed test leave `test/test_sim_kill.lua`. The file's fixed tests of the simulator stay.

## Why it holds

**Property.** After any sequence of crashes and restarts, every Neovim that syncs shows what the files hold, and the files hold every add that returned success.

- **Rule 1, torn at a write only** (`test/sim_fs.lua` `S.kill`): a crash leaves a torn segment tail or pid file, never a torn rename or name.
- **Rule R1, a start is a new process.** Memory, descriptors, flocks and the test's own records of the process die with it; quickfix-review-nvim-b9m6 keys those records by process. A start draws random bytes the dead process never drew, so ids, eids and lock folder names never repeat. Only files carry over. A reused pid looks alive to a lock from the moment it starts.
- **Rule R2, the ending settles.** Every slot is alive and has taken the lock alone before the final comparison. So a crash-left lock is cleared by its own pid or broken as dead, and the comparison never runs against a run cut short.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_crash.lua test/test_sim_kill.lua test/test_sim_power.lua test/test_sim_adopt.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) A killed slot started again runs as a new pid with an empty store, and the old coroutine never makes another fs call. A second start of a live slot raises. Two starts of one slot draw different random bytes.
- [ ] (commit 1) Over 3000 seeded kills, a write in flight lands none, part and all, each between 25 % and 42 %. The power-loss and adopt properties still meet their coverage lists over the default seeds.
- [ ] (commit 2) Over the default seeds, every name on the required list is reached.
- [ ] (commit 2) One seed run twice gives the same trace.

### Manual

- [ ] (commit 2) Remove the leading `\n` that `log.append` writes after a torn tail. `crash` fails on a later append running on from the torn line.

## Other steps

- [ ] (commit 1) State Rule R1 in the `test/sim_fs.lua` header beside the kill rules, and add it to the failing-seed bullet's list of rules.

## Do not

- Do not let a coroutine of a dead slot run again, not even to finish a call. A restart is a new coroutine (Rule R1).
- Do not retune the crash chances down to make a required name easier to reach by aiming. Raise the seeds or the chance, so crashes stay unaimed.

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `S.kill` marks the actor killed, and `S.run` resumes only actors not killed, so a killed actor never runs again.

**E4.** Measured 2026-11-29, before commit 4373d7c, by wrapping `sim_fs.new` in a throwaway runner over `test/test_sim_kill.lua`: the median `S.picks` over the 225 simulations the file made (200 property seeds, fixed tests included) was 1610, the maximum 31131.

### Lists

**E2.** `test/test_sim_kill.lua` aims its kill at a listed kind: `grep -c '^local TARGETS' test/test_sim_kill.lua` → prints `1`, after prints `0`

**E3.** `test/sim_fs.lua` draws a torn write's bytes uniformly: `grep -cF 'rng:int(0, #call.data)' test/sim_fs.lua` → prints `1`, after prints `0`
