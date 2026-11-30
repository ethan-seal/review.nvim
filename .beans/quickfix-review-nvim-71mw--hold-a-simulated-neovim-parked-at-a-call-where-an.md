---
# quickfix-review-nvim-71mw
title: Hold a simulated Neovim parked at a call where an invariant is closest to breaking
status: draft
type: feature
created_at: 2026-11-29T21:47:31Z
updated_at: 2026-11-29T21:47:31Z
parent: quickfix-review-nvim-9vd3
blocked_by:
    - quickfix-review-nvim-ycgx
    - quickfix-review-nvim-mjua
---

## Review

**Decision: A seeded run can hold a Neovim parked at a call where an invariant is closest to breaking, while the others run on.**
- Directed scheduling: the calls are the lock's private folder before its pid write, a segment's link before its temp's removal, a write before its fsync, the locked function, and the other kinds the kill run names.
- A third of the seeds draw `danger` (the rest `uniform` or `pct`, quickfix-review-nvim-ycgx). `QFR_SCHEDULE=danger` forces it.
- A held Neovim gets more picks at its call, so a crash, freeze or power cut lands there more often; chances per pick stay as they are.
- Tests only.

| Situation | What you'll see |
|---|---|
| `scripts/test.sh` | a `danger` run's trace opens with `schedule: danger, holds at linked, fsync`, then `hold one at unlink seg.tmp (linked) for 23 picks` |
| `QFR_SCHEDULE=danger scripts/test.sh` | every faults run holds; the journal and writer runs draw `uniform` or `pct` as if it were unset |
| The default seeds never hold at a kind | `faults: the default seeds never held at: <kinds>` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the priority schedule and the variable, quickfix-review-nvim-ycgx; aiming a crash itself, not planned.

**My choices, unconfirmed:**
- The name `danger`; a third of the seeds; 1 to 3 kinds per run.
- A danger call is held with chance 1 in 2, for 1 to 60 picks; if every ready Neovim is held, the holds lift.

**Terms:** *hold*: passing over a Neovim parked at a danger call for some picks while another can run. Code: `S.plan_schedule`.

**Background.** An actor parked at an fs call has it in `S.pending`, and one in a wait or `S.spin` has none [E1]. The kill and freeze runs name the kinds of such a call with their own `kinds_of` and aim one fault at one kind [E2]. A uniform pick passes over a parked Neovim only by chance, so others rarely run through a window of one or two calls.

## The edit

### Commit 1: Hold a parked Neovim in the schedule

A `danger` mode of the quickfix-review-nvim-ycgx schedule: the pick skips a parked Neovim for a while. `S.plan_schedule` takes `opts.kinds` (the names a run may hold at) and `opts.danger(name, call)` (the call's kinds as a set). `danger` joins the draw only when both are given.
- The plan draws 1 to 3 kinds. A ready actor whose pending call has one is judged once per call, per actor table: held with chance 1 in 2 for 1 to 60 picks.
- The pick chooses uniformly among ready actors not held, else among all.
- Draws come from the plan's generator, not `rng`. Each hold is traced, and `S.held` counts holds by kind.

### Commit 2: Hold in the faults run

`faults` passes the kinds of `check.kinds_of` and `fsync`, and a `danger` built from `check.kinds_of` with the run's per-process records, which returns `fsync` for a pending fsync. Its required list gains `held:<kind>` for each. The journal and writer runs pass neither.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_lock.lua test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh && QFR_SCHEDULE=danger scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Three actors writing, kinds `write`: over 100 seeds a held actor's write is made no earlier than its hold's end while another actor is ready, and a lone actor held still finishes.
- [ ] (commit 1) With no `opts.danger`, `danger` never comes up over 30 seeds, also with the variable set. One seed twice gives one trace.
- [ ] (commit 2) Over the default seeds `faults` holds at every kind of its list.

### Manual

- [ ] (commit 1) Make the pick ignore holds. The three-actor test fails.

## Do not

- Do not judge a parked call again at each pick: hold lengths would add up and a Neovim would stay parked for the run.
- Do not key a hold by actor name: a restarted slot would inherit the dead Neovim's hold.

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `turn` puts the call an actor is about to make in `S.pending[actor]` and yields; `fs.fsync` parks with `op = 'fsync'`; a store's wait and `S.spin` yield without a pending call.

**E2.** `test/test_sim_kill.lua` and `test/test_sim_freeze.lua` each define `kinds_of(S, ctx, name, pid, call)`, a set of kinds for a pending call, and aim one fault at the first call of a kind.
