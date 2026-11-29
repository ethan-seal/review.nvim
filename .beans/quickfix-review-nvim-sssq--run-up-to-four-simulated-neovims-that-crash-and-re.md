---
# quickfix-review-nvim-sssq
title: Run up to four simulated Neovims that crash and restart at any call
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T21:07:38Z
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
| The default seeds never reach a required crash situation (My choices) | `crash: the default seeds never reached: <names>` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** other faults, quickfix-review-nvim-5imt; more seeds, quickfix-review-nvim-91zq; the shared checks, quickfix-review-nvim-b9m6.

**My choices, unconfirmed:**
- Each seed draws two to four Neovims.
- Each run draws a crash chance per file operation of each Neovim: 1 in 1000, 1 in 200 or 1 in 50.
- A crashed Neovim restarts after 0 to 200 picks. One restart in four reuses the dead pid.
- The situations to reach: a crash in each kind of call the old kill test crashed in, the outcomes those crashes produced, two to four Neovims, a Neovim crashed twice, and a restart on the dead pid.

**Terms:** *pick*: one scheduler resume of a simulated Neovim, up to its next file operation or wait. Code: `S.picks`.

**Background.** `S.kill` ends an actor for good [E1]. The killed-store run kills one store at a call of a kind drawn from `TARGETS`, or once it is done [E2]. A store C then adds until it takes the lock, and may kill a store blocking it. A write in flight lands a uniform 0 to n of its n bytes, so none and all come up once in n + 1 [E3].

## The edit

### Commit 1: Start a killed Neovim again in the simulator

Each start is a new process with an empty store over the same files.
- `S.start(name, pid, fn)`: a new store on `pid`, coroutine and actor table, set in `S.actors` at once. Start k seeds its generator with `gen.rng(seed * 1009 + 500 + k)`, a range no other generator of the run uses, never with another generator's draw. It joins the running `S.run`, whose list `S` now keeps, replacing the dead entry; it refuses a live slot and resets the slot's `S.calls`.
- `S.kill` also drops the victim's `S.flock_failed` entry, and `S.only` when it names it. Its default `bytes` becomes none, a seeded part, or all, a third each; the power-loss and adopt runs are retuned if their coverage drops, never shortened.
- The trace names each start and its pid.

### Commit 2: Crash and restart Neovims at any call in a seeded run

`crash` runs the seed's slots on seeded adds, syncs and snapshot reads, with the old run's clock steps. At each pick, each live slot parked at a file operation crashes with the run's chance, and restarts later with a new workload.
- **Per crash**: quickfix-review-nvim-b9m6's `kinds_of`, `check_inflight`, `check_files` and `check_attempt`. The test's own wrappers of `segment.create`, `log.append` and marker seeding keep per-process records (`creating`, `appending`, `snap_atomic`, a step watch), which the kill hook clears; every start updates `ctx.by_pid`.
- **Rule R2**: no draws while `S.only` is set. When draws stop, every live slot syncs and is compared with the oracle. Then dead slots restart, each adds alone until it takes the lock (a timeout on a live pid lets that pid's slot go next), and every slot syncs and must equal the oracle, with every acknowledged add and the lock free.

### Commit 3: Remove the killed-store run

The killed-store property, its run, its wrappers, `TARGETS`, `COVERAGE` and its same-seed test leave `test/test_sim_kill.lua`. The file's fixed tests of the simulator stay.

## Why it holds

**Property.** After any sequence of crashes and restarts, every Neovim that syncs shows what the files hold, and the files hold every add that returned success.

- **Rule R1, a start is a new process.** Memory, descriptors, flocks and every record of the process die with it: the lock observer's (quickfix-review-nvim-b9m6), the simulator's (commit 1) and the run's (commit 2). Each start's generator has its own seed, not a shifted stream, so ids, eids and lock folder names do not repeat. A reused pid looks alive to a lock from the moment it starts. Crashes stay torn at a write only (`S.kill` Rule 1).
- **Rule R2, checks see a still world.** No crash or restart lands while a checked attempt runs alone, so the lock state `check_attempt` read at its start stays true. When draws stop, every slot's view is compared before any repair append, so a segment a crash left torn is read as it is; then every slot takes the lock alone before the final comparison.

**Not covered:** views between two crashes mid-run are not compared; only snapshot reads are checked there.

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
- [ ] (commit 2) Over the default seeds, crashes land in each of: taking, holding and releasing the lock, opening and writing the pid file, an append, a segment, marker and snapshot temp write, a snapshot just named, a linked segment, a seal, a stale-lock break. Also reached: a torn pid file naming a live process, a marker temp torn before its marker existed, a restart rewriting a torn temp, a clock step inside a checked attempt, runs of two, three and four Neovims, a slot crashed twice, a restart on the dead pid, a timed-out attempt's blocker taking the lock next.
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

### Lists

**E2.** `test/test_sim_kill.lua` aims its kill at a listed kind: `grep -c '^local TARGETS' test/test_sim_kill.lua` → prints `1`, after prints `0`

**E3.** `test/sim_fs.lua` draws a torn write's bytes uniformly: `grep -cF 'rng:int(0, #call.data)' test/sim_fs.lua` → prints `1`, after prints `0`
