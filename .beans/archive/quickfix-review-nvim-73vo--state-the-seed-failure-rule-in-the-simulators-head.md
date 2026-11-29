---
# quickfix-review-nvim-73vo
title: State the seed-failure rule in the simulator's header
status: scrapped
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-29T01:59:19Z
updated_at: 2026-11-29T02:37:29Z
parent: quickfix-review-nvim-dl1m
---

## Review

**Refactor: the `test/sim_fs.lua` header states the rule for a seed that fails on today's code.**

**For:** the simulator beans under quickfix-review-nvim-dl1m and quickfix-review-nvim-r0oe, which cite the header instead of each restating the rule, as djkn did and deq9 and dl1m did until it moved here.

**Not in this bean:** the disk, process and clock models the header already states, unchanged.

**Background**: the header describes the simulated fs, its scheduler and its durable state [E1]. Three Property comments say half of the rule, that the checks judge the plugin, not the simulator: the clocks', `S.kill`'s and `S.power_loss`'s [E2]. The other half, stop as blocked and file the fix first, never weaken the model, is in bean text only, last in the archived djkn bean's Do not [E3].

## The edit

### Commit 1: State the seed-failure rule in the simulator's header

The header comment of `test/sim_fs.lua` gains one bullet after "Durable state": a seed that breaks a property on today's code is a plugin bug until shown otherwise; no check is weakened, nor any Rule of the clocks (C1-C3), the kill (1-2) or the power cut (P1-P2), to make it pass; the bean stops as blocked with the seed and the steps that ran, and the fix is filed first. Start from djkn's wording [E3]. Code is untouched.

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

**E2.** `test/sim_fs.lua`: the clocks' Property says the checks judge the store by the ages it could have seen; `S.kill`'s, that the checks judge production code, not the simulator; `S.power_loss`'s, that they judge the plugin's fsync discipline, not the simulator.

**E3.** `.beans/archive/quickfix-review-nvim-djkn--cut-the-power-at-any-step-of-a-seeded-run.md` Do not: "Do not weaken the disk model when a seed loses an acknowledged add on today's code: that is a plugin bug. Stop the bean as blocked with the seed and steps, so its fix is filed first (Rule P1)."


## Scrapped

A comment-only change needs no bean: made directly in 43a686d, "State the seed-failure rule in the simulator's header", which adds the rule as a bullet after "Durable state" in the `test/sim_fs.lua` header.
