---
# quickfix-review-nvim-9vd3
title: Search for simulated runs that break a chosen invariant
status: draft
type: epic
created_at: 2026-11-29T21:39:56Z
updated_at: 2026-11-29T21:39:56Z
---

## Review

**Decision: Search for runs that break a chosen invariant, instead of only running seeds 1 to N.**
- Long runs over fresh seeds (quickfix-review-nvim-91zq, already filed in quickfix-review-nvim-ywcj).
- Swarm runs: each seed turns off a random subset of the workload and faults.
- Schedules aimed at bugs: priority schedules with a few change points, and switches between Neovims where an invariant is closest to breaking.
- A search that records each run's draws, scores how close the run came to breaking an invariant, and mutates the draws of the best runs.
- Mutation testing of the checks: known bugs injected into the plugin, each caught by some property.
- Tests and test tooling only. The plugin changes only where a search finds a real fault, filed first as its own bug.

**Breaks or can't be undone:** nothing.

**Not in this epic:** shrinking a failure once found, its own epic; nightly and server soaks, quickfix-review-nvim-ywcj.

**My choices, unconfirmed:** none beyond each bean's own.

## Subtasks, in order

| Bean | What | Blocked by |
|---|---|---|
| quickfix-review-nvim-91zq | Seed ranges and soak mode (already under quickfix-review-nvim-ywcj) | — |
| quickfix-review-nvim-b2in | Record and replay every faults-run choice as a tape | quickfix-review-nvim-mjua |
| quickfix-review-nvim-ycgx | PCT-style priority schedules | quickfix-review-nvim-sssq |
| quickfix-review-nvim-71mw | Bias scheduling toward invariant danger points | quickfix-review-nvim-sssq |
| quickfix-review-nvim-h0t1 | Swarm runs with random subsets of workload and faults | quickfix-review-nvim-5imt |
| quickfix-review-nvim-p5q2 | Mutation tests for seeded invariants | — |
