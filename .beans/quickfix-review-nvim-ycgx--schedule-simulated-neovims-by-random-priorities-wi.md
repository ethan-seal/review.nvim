---
# quickfix-review-nvim-ycgx
title: Schedule simulated Neovims by random priorities with a few change points
status: draft
type: feature
created_at: 2026-11-29T21:46:32Z
updated_at: 2026-11-29T21:46:32Z
parent: quickfix-review-nvim-9vd3
blocked_by:
    - quickfix-review-nvim-mjua
---

## Review

**Decision: A seeded simulation run can order its Neovims by random priorities with a few change points, as well as by today's uniform draw at every file operation.**
- Probabilistic concurrency testing (PCT): the Neovim with the highest priority that can run keeps running until a change point drops it below the rest. That makes the long solo stretches a uniform draw almost never makes [E3].
- Each seed draws `uniform` or `pct`, half each; the seed replays it. `QFR_SCHEDULE=uniform` or `pct` forces one.
- Tests only. Fixed tests keep the uniform draw.

| Situation | What you'll see |
|---|---|
| `scripts/test.sh` | each seeded run's trace opens with `schedule: uniform` or `schedule: pct, change points at picks 212 640` |
| `QFR_SCHEDULE=pct scripts/test.sh` | every seeded run uses it; the default seeds' coverage lists are not judged |
| `QFR_SCHEDULE=fifo scripts/test.sh` | `QFR_SCHEDULE must be uniform or pct, not "fifo"` |
| A seeded run fails with the variable set | `<test>: failed on seed <n> (QFR_SCHEDULE=pct QFR_SEED=<n> replays it)` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** holding a Neovim parked where an invariant is closest to breaking, quickfix-review-nvim-71mw; the rest of the epic quickfix-review-nvim-9vd3.

**My choices, unconfirmed:**
- The variable, the names `uniform` and `pct`, the half-and-half draw.
- 1 to 3 change points per run, each at a pick in 1 to 1500 (the median seeded run takes 900 to 1600 picks, measured).
- The trace line.

**Terms:** *change point*: a pick, drawn before the run, at which the Neovim about to run drops below every other for the rest of the run. Code: `S.plan_schedule`.

**Background.** `S.run` draws the next actor uniformly among those ready, from the `rng` that `S.kill`, `S.freeze` and `S.power_loss` also draw from [E1]. Among k ready Neovims a solo stretch of n picks has chance about k^-n, so a bug that needs one Neovim far ahead of another is rarely reached. `S.plan_clock` already plans a run's clock steps by pick number, counted across every `S.run` call of one simulation [E2].

## The edit

### Commit 1: Pick the next actor through one function

The pick is one replaceable function on `S`, uniform by default. `S.run` calls it with the ready list; it draws `rng` exactly as today, so every trace of every seed is unchanged.

### Commit 2: Schedule by priorities with change points

`S.plan_schedule(rng, mode)` sets the pick for a run: `uniform` leaves it and draws nothing; `pct` sets the priority pick. Called with no mode it reads `QFR_SCHEDULE`, else draws one from `rng`; any other value of the variable raises the message in the table.
- `pct` draws from `rng` only at plan time (the change points) and when an actor first becomes ready (its priority). It picks the highest-priority ready actor, ties in list order.
- At a change point the actor that would run drops below every priority, to -1 for the first point, -2 for the next; then the highest of the rest runs.
- Priorities belong to the actor table, not its name.
- The trace gets the two lines of the table, and a line at each drop.

### Commit 3: Plan a schedule in every seeded run

Beside each `S.plan_clock` call, `S.plan_schedule` with a generator of its own seed range. `gen.check`'s failure hint prefixes `QFR_SCHEDULE=<mode> ` when the variable is set. `gen.default_range()` is false while it is set, so the coverage guards it feeds skip.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_lock.lua test/test_sim_journal.lua test/test_sim_writer.lua
```
→ exit 0

```sh
scripts/test.sh && QFR_SCHEDULE=pct scripts/test.sh && QFR_SCHEDULE=uniform scripts/test.sh
```
→ exit 0

- [ ] (commit 2) Three actors of 100 fs calls each, none waiting: over 200 seeds the actor changes at most 3 + 2 times per run (the points and two finishes), and each actor runs first in some seed.
- [ ] (commit 2) The pick after a change point's trace line is another actor, which keeps running until it finishes or the next point. An actor added at pick 50 draws its priority and is traced. A second `S.run` continues the points by `S.picks`.
- [ ] (commit 2) One seed twice gives one trace. `uniform` draws nothing from the generator it is given. Over 20 seeds with no variable both modes come up.
- [ ] (commit 3) Over the default seeds every seeded property still reaches its coverage lists, with `pct` seeds in the draw.
- [ ] (commit 3) A failing seed under `QFR_SCHEDULE=pct` prints the prefixed hint, and that command replays it.

### Manual

- [ ] (commit 2) Make the `pct` pick uniform. The three-actor test fails.
- [ ] (commit 1) For seeds 1 to 50 of each seeded property, traces before and after are byte for byte the same.

## Other steps

- [ ] (commit 2) Describe both schedules in the header of `test/sim_fs.lua`, beside the clocks.

## Do not

- Do not key priorities or change points by actor name. A restarted slot reuses its name and would inherit the dead Neovim's low priority.

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `S.kill` (the bytes that land), `S.freeze` (before or after) and `S.power_loss` draw from the `rng` given to `sim_fs.new`, the one `S.run` picks with.

**E2.** `test/sim_fs.lua` `S.plan_clock` stores steps by pick number and `S.run` takes them once `S.picks` reaches it; `S.picks` is not reset between `S.run` calls.

### Lists

**E3.** `test/sim_fs.lua` `S.run` takes each pick from one uniform draw: `grep -cF 'ready[rng:int(1, #ready)]' test/sim_fs.lua` → prints `1`, after prints `0`
