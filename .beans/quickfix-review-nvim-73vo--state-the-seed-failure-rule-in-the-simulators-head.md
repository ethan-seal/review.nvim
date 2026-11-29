---
# quickfix-review-nvim-73vo
title: State the seed-failure rule in the simulator's header
status: draft
type: task
tags:
    - refactor
created_at: 2026-11-29T01:59:19Z
updated_at: 2026-11-29T01:59:19Z
parent: quickfix-review-nvim-dl1m
---

## Review

**Refactor: the `test/sim_fs.lua` header states the rule for a seed that fails on today's code.**

**For:** quickfix-review-nvim-deq9 and the other simulator beans under quickfix-review-nvim-dl1m, each of which repeats the rule in its own text; once it lives by the simulator, they cite nothing and drop the repeat.

**Not in this bean:** the disk, process and clock models the header already states, unchanged.

**Background**: the header describes the simulated fs, its scheduler and its durable state [E1]; only `S.kill`'s comment says the checks judge production code, not the simulator [E2]. The rest of the rule (stop as blocked, file the fix first, never weaken a check or the disk model) is in bean text only, the dl1m epic's Shared hazards among them.

## The edit

### Commit 1: State the seed-failure rule in the simulator's header

The header comment of `test/sim_fs.lua` gains one paragraph: a seed that breaks a property on today's code is a plugin bug until shown otherwise; no check and no part of the disk, process or clock model is weakened to make it pass; the bean stops as blocked with the seed and the steps that ran, and the fix is filed first. Code is untouched.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_writer.lua
```
→ exit 0

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` header: states the simulated fs, flock, directories, times, processes, stores and durable state.

**E2.** `test/sim_fs.lua` `S.kill` comment: after a kill the files hold what the dead Neovim would leave on a real kernel, so the checks against them judge production code, not the simulator.
