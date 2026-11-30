---
# quickfix-review-nvim-0xi3
title: Shrink a failing simulated run from its recorded tape
status: draft
type: feature
created_at: 2026-11-29T22:02:22Z
updated_at: 2026-11-29T22:02:22Z
parent: quickfix-review-nvim-en21
blocked_by:
    - quickfix-review-nvim-b2in
---

## Review

**Decision: Minimize a replayable simulated failure while preserving the same failing property.**
- Every failing run can be replayed from its recorded tape without rerunning other seeds.
- The shrinker removes draws and reduces choice values, retaining a candidate only when the same property still fails.
- Tests and test tooling only; the plugin does not change.

| Situation | What you'll see |
|---|---|
| A seeded property fails and shrinking is enabled | The failure includes the original seed, a minimized tape file, and a replay command |
| A minimized tape is replayed | The same property fails with the same first failure message |
| No smaller candidate preserves the failure | The smallest candidate found and the original failure are reported |

**Breaks or can't be undone:** nothing.

**Not in this bean:** recording/replaying all run choices, quickfix-review-nvim-b2in; guided search that mutates tapes for a score, quickfix-review-nvim-9vd3.

**My choices, unconfirmed:** shrinking is opt-in; a shrink result is locally minimal under the implemented draw-removal and value-reduction operations, not a global minimum.

**Background.** `gen.check` stops at the first failing seed and prints its trace, but generators are initialized from the seed, so there is no smaller representation of that run today [E1]. The tape source in quickfix-review-nvim-b2in exposes named streams and replayable draws [E2].

## The edit

### Commit 1: Shrink a failing tape and save its replay

Add an opt-in shrink mode to the property runner. Starting from the failing tape, try deleting contiguous draw ranges and replacing draws with lower values in their recorded ranges. Keep a candidate only when it still fails the same property with the same first failure message. Continue until no single supported reduction preserves that failure. Save the minimized tape under the test output directory and print a command that replays only that tape and property.

## Verify

### Tests

```sh
scripts/test.sh test/test_tape.lua test/test_gen_journal.lua test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) A deterministic injected failure minimizes to a shorter tape; its saved replay fails with the same property and first failure message.
- [ ] (commit 1) A failure that depends on every draw cannot be reduced; the original tape is saved and replayed unchanged.
- [ ] (commit 1) Shrink disabled: existing seeded failure text and trace stay unchanged.

### Manual

- [ ] Add one scheduler choice to a deterministic race failure, enable shrinking, and verify the resulting tape has fewer picks and still fails the same assertion.

---

## Evidence

### Code

**E1.** `test/gen_journal.lua` `M.check` runs seeds and stops on the first failure, reporting the seed and generated trace; `M.rng` deterministically derives all draws from a seed.

**E2.** `quickfix-review-nvim-b2in` defines named streams and a record/replay tape source for the faults run.
