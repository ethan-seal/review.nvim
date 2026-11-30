---
# quickfix-review-nvim-h0t1
title: 'Swarm runs: each seed turns off a random subset of the workload and faults'
status: draft
type: feature
created_at: 2026-11-29T21:46:39Z
updated_at: 2026-11-29T21:46:39Z
parent: quickfix-review-nvim-9vd3
blocked_by:
    - quickfix-review-nvim-5imt
---

## Review

**Decision: Add a `swarm` run to `faults` in which each seed turns off a random subset of the workload's actions, snapshot cache sizes and fault kinds.**
- Swarm testing: a feature always on can hide a bug that shows only without another. The fixed combinations keep every workload action.
- `QFR_FAULTS=swarm` runs it alone; the default `faults` run includes it.
- Tests only: nothing else changes.

| Situation | What you'll see |
|---|---|
| A swarm run finds the review wrong | `faults swarm: failed on seed <n> (QFR_FAULTS=swarm QFR_SEED=<n> replays it)`, the trace opening with `swarm off: <features>`, then the check that failed |
| The default seeds turn a feature off in too few or too many seeds | `faults swarm: <feature> was off in <k> of <n> seeds, not 40 % to 60 %` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the fixed combinations and kinds, quickfix-review-nvim-5imt and quickfix-review-nvim-mjua; swarm for other tests' workloads, not planned.

**My choices, unconfirmed:**
- Each feature is off in one seed in two, independently. A kind left on draws its amount as in a pair.
- Features: the actions `sync`, `snapshot save` (each add anchored in a snapshot) and `snapshot read` (acknowledged snapshots read back between steps); cache sizes 0, 1 and 8 (when all draw off, 8 stays on); every kind in the table. Adds are never off.
- Swarm runs on every default seed, and each feature must be off in 40 % to 60 % of them.

**Background.** A fault run's workload is fixed: each step is a sync one time in three and an add otherwise, each add is anchored in a snapshot, acknowledged snapshots are read back before one step in four, and a store keeps 0, 1 or 8 snapshots in memory [E1][E2]. quickfix-review-nvim-5imt runs each kind alone, every pair and all together, 40 seeds each. So no seed runs three of four kinds, or runs without syncs, without snapshots or with one cache size.

## The edit

### Commit 1: Let a fault run switch off workload actions and cache sizes

A feature set the run takes, one switch per workload action and cache size; none given means all on, and every trace stays as it is. An action that is off is replaced by an add: `sync` off makes every step an add, `snapshot save` off makes adds carry no snapshot, `snapshot read` off drops the read before a step. A cache size that is off is never drawn for a store. A check judges what the run did: with saves off there is no acknowledged snapshot to read or find [E3].

### Commit 2: The swarm combination

`swarm` joins the table's combinations (rule T1 of quickfix-review-nvim-5imt) and runs every default seed. For seed n it draws each feature's switch from a generator seeded from the seed and the feature's name, so a feature added later leaves every other switch as it was (rule T2 there). The trace opens with `swarm off: <features>`, or `swarm off: nothing`. After the default seeds, each feature's off count is checked against the 40 % to 60 % bound.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) With every feature on, `faults` traces for seeds 1 to 50 are byte for byte those before.
- [ ] (commit 1) A run with `sync` off traces no sync step; with `snapshot save` off no snapshot line; with `snapshot read` off no `get` line; with cache sizes 0 and 1 off every store keeps 8.
- [ ] (commit 2) A feature added to the list leaves every other feature's switch unchanged on seeds 1 to 50.
- [ ] (commit 2) `QFR_FAULTS=swarm QFR_SEED=<n>` gives the trace seed n has in the default run.

### Manual

- [ ] (commit 2) Make the switch draw always answer on. `faults` fails with `faults swarm: <feature> was off in 0 of <n> seeds, not 40 % to 60 %`.

## Do not

- Do not draw a switch from the run's, the scheduler's or a store's generator. Adding a feature would reshuffle every seed (rule T2).
- Do not skip a check because a feature is off, or name a feature in a check. It judges what the run did.

---

## Evidence

### Code

**E1.** `test/test_sim_kill.lua` `run` takes each step as a sync when `my:int(1, 3) == 1` and an add otherwise, and reads the acknowledged snapshots before a step when `cache:int(1, 4) == 1`; its context sets `snap_rng`.

**E3.** `test/sim_check.lua` `check.add` anchors a note in a snapshot only when `ctx.snap_rng` is set, and `check_gets` returns at once when no snapshot was acknowledged.

### Lists

**E2.** `test/sim_check.lua` draws the snapshot cache sizes from one list: `grep -cF 'M.CACHE_SIZES = { 0, 1, 8 }' test/sim_check.lua` → prints `1`
