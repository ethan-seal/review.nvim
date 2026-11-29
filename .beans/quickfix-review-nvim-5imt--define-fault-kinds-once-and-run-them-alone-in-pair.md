---
# quickfix-review-nvim-5imt
title: Define fault kinds once and run them alone, in pairs and all together
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:44:59Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-sssq
    - quickfix-review-nvim-91zq
    - quickfix-review-nvim-b9m6
---

## Review

**Decision: Define each fault kind once, with named amounts, and run every kind alone, every pair, and all of them together.**
- One test runs every combination of faults; any failing run replays from its seed and combination.
- Kinds in this bean: crashes with restarts, wall-clock steps, power cuts.
- Tests only: the plugin does not change. The power-cut test and the crash test become part of this test.

| Situation | What you'll see |
|---|---|
| A combination finds the review wrong | `faults crash,power: failed on seed <n> (QFR_FAULTS=crash,power QFR_SEED=<n> replays it)`, the steps that ran with every fault and the amounts drawn, then the check that failed |
| `QFR_FAULTS=<combination> scripts/test.sh test/test_sim_faults.lua` | only that combination runs: `crash=high` names a kind alone at one amount, `crash,power` a pair |
| The default seeds never reach a kind's required name where it runs alone | `faults: <kind> alone never reached: <names>` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** freezes, descriptor limits and a file at the lock path, quickfix-review-nvim-mjua.

**My choices, unconfirmed:**
- The table is `test/sim_faults.lua`, and the test `faults` lives in `test/test_sim_faults.lua`.
- Every kind has the amounts `low`, `mid` and `high`. A kind alone runs at each amount; in pairs and in all-together runs, each seed draws each kind's amount.
- Each combination gets 40 of the default seeds.
- Crash chance per step is 1/1000, 1/200 or 1/50. Clock steps per run are 1, 3 or 8, and one `high` run in two steps back an hour. Power cuts per run are 1, 2 or 4.
- After each cut the simulated Neovims start again.

**Background.** Each fault has its own property and run, and its fault and checks hook in through the single `S.on_step` field and its own lock wrapper [E1]. The crash run also puts its wall-clock steps inside its lock wrapper. So no run can hold two faults today.

## The edit

### Commit 1: Move the crash and power-loss runs into `test/sim_faults.lua`

Behaviour-preserving. Both runs move there with their checks. Each run takes a list of hooks `{ arm(run, params), step(run), check(run) }`, and one `S.on_step` calls every `step`, in list order. The crash run's crash and its lock-attempt clock step become two hook entries. The power-loss run's cut becomes one entry. The `crash` and power-loss properties call the moved runs and keep their seeds and traces. `gen.check` takes `opts.replay`, the text in front of `QFR_SEED=<n>` in its hint; today's callers pass none.

### Commit 2: The fault table and the combinations

`test/sim_faults.lua` gets the one list of kinds: a name, amounts (name → parameters), a required list, and the hooks. The combinations come from the list alone (rule T1). `faults` runs each through one run, whose hooks are the kinds' in list order. `crash` and `clock` are the first kinds, and `test/test_sim_crash.lua` goes. The run owns the slots: a kind asks it to crash a slot or cut the power, and the run schedules every restart, dropping a slot's pending restart when a cut restarts it. The crash-plus-clock pair takes over the old crash run's step-inside-an-attempt coverage.

### Commit 3: Power cuts as a fault kind

`power` cuts at seeded steps, as many as its amount says. After each cut the run restarts every slot, and the first attempt made alone after each reboot goes through `check_attempt`. Its required list is the power-loss run's coverage list, measured where each cut lands. The power-loss property, its run and its same-seed test leave `test/test_sim_power.lua`; the file's fixed tests of the simulator stay.

## Why it holds

**Property.** Under any combination of the kinds, every Neovim that syncs shows what the files hold. The files hold every add acknowledged and not lost to a later power cut by Rule P1.

- **Rule T1, one place.** Combinations are computed from the list, so a new kind joins alone, every pair and the all-together run with no other edit.
- **Rule T2, plans before the run.** Each kind draws its plan (amount, when it fires, its parameters) before the run, from a generator seeded from the seed and the kind's name, so a kind added to a combination leaves the others' plans unchanged. `QFR_FAULTS` replays a combination, never an amount it drew, so the replay draws the same.
- **Rule T3, a cut ends earlier baselines.** A check that saves what the files held at a crash (bytes that landed, a torn temp, a marker) judges it only until the next cut. After a cut it judges what the disk kept, as the power-loss run does.

**Not covered:** combinations of three or more short of all, once there are four kinds or more.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_faults.lua test/test_sim_power.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) For seeds 1 to 50, `crash` and power-loss traces are byte for byte those before the move.
- [ ] (commit 2) A kind added to the list in the test appears alone at each amount, in one pair with each other kind, and in the all-together run. The other kinds' plan lines stay the same.
- [ ] (commit 2) The failure message's `QFR_FAULTS=… QFR_SEED=<n>`, run alone, gives the same trace as the failed run.
- [ ] (commit 3) Over the default seeds, `power` alone reaches the old coverage list. In a pair with `crash`, a cut lands with a slot dead and a restart's add is acknowledged.

### Manual

- [ ] (commit 3) Remove the fsync from `log.append`. `faults` fails in a combination holding `power`, naming it.

## Other steps

- [ ] (commit 2) Put the property and rules T1–T3 in the header of `test/sim_faults.lua`.

## Do not

- Do not draw a kind's plan from the scheduler's or a store's generator. Adding a kind would reshuffle every combination (rule T2).

---

## Evidence

### Lists

**E1.** Each fault property hooks its fault through `S.on_step`: `rg -l 'S.on_step = function' test/test_sim_kill.lua test/test_sim_power.lua test/test_sim_freeze.lua test/test_sim_fds.lua test/test_sim_lock_file.lua` → 5 lines
