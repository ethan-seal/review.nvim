---
# quickfix-review-nvim-p5q2
title: Prove seeded simulation checks catch named mutants
status: draft
type: feature
priority: normal
created_at: 2026-11-29T22:02:22Z
updated_at: 2026-11-29T22:04:07Z
parent: quickfix-review-nvim-9vd3
blocked_by:
    - quickfix-review-nvim-sssq
    - quickfix-review-nvim-5imt
    - quickfix-review-nvim-mjua
---

## Review

**Decision: Prove each seeded simulation property catches a representative bug by injecting that bug during the test.**
- Mutants change loaded module functions in the test process only; no source files are edited.
- Every mutant names a property that must fail and fails the mutation run if it survives.
- Tests and test tooling only.

| Situation | What you'll see |
|---|---|
| A mutant is caught by its assigned property | The mutation check passes and names the mutant and failing property |
| A mutant survives the default seed set | `mutation: <name> survived; expected <property> to fail`, nonzero exit |
| A mutant causes an unrelated failure | `mutation: <name> failed outside <property>`, nonzero exit |

**Breaks or can't be undone:** nothing.

**Not in this bean:** random subsets of workload and fault kinds, quickfix-review-nvim-h0t1; the fault table and combinations, quickfix-review-nvim-5imt.

**My choices, unconfirmed:** mutations are test-local wrappers around loaded module functions, not edits to source files; a mutant must be caught over the default seeds.

**Background.** The seeded properties use independent oracles and replayable seeds, but the suite does not deliberately break production behavior to prove the checks detect it [E1]. The snapshot-cache bean records a manual wrong-cache experiment, and the lock-file test describes manually breaking refusal behavior [E2].

## The edit

### Commit 1: Add a runner for named test-local mutants

Add `test/test_sim_mutations.lua` and include it in `test/run.lua`. Each mutant installs a wrapper for one production function, runs only its assigned seeded property, then restores the function even when the property errors. A mutant passes only when that property fails and its failure is attributable to the intended assertion; otherwise report the mutant and property. Include at least: omit the event fsync before an add is acknowledged; skip lock pid liveness; publish a lock without the atomic rename; skip snapshot directory fsync; return wrong lines on a snapshot cache hit. Use enough seeds to demonstrate each intended property catches its mutant.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_mutations.lua test/test_sim_faults.lua test/test_sim_crash.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Every named mutant is caught by its assigned property over deterministic seeds; the runner reports any survivor with its name.
- [ ] (commit 1) A mutant whose wrapper raises an unrelated error is not counted as caught; original module functions are restored after both success and failure.
- [ ] (commit 1) Run the seeded properties without mutations after the runner; traces and outcomes match the unmutated run.

### Manual

- [ ] Remove one assertion from the assigned property in a throwaway working tree; its mutant survives and the runner fails naming it.

---

## Evidence

### Code

**E1.** Seeded simulator properties run through `gen.check` and report a replayable failing seed; `gen.oracle` computes journal comments independently of the production reducer.

**E2.** `test/test_sim_kill.lua` checks acknowledged snapshots and lock recovery, while `test/test_sim_lock_file.lua` checks refusal of a plain file at the lock path; neither has an automated mutant runner.
