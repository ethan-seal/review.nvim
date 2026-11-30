---
# quickfix-review-nvim-en21
title: Shrink a failing simulated seed to the smallest failing run
status: draft
type: epic
created_at: 2026-11-29T21:39:56Z
updated_at: 2026-11-29T21:39:56Z
---

## Review

**Decision: Reduce a failing simulated seed to the smallest run that fails the same check.**
- A failure today prints its seed and the whole trace; nothing makes it shorter.
- Replays a failure from the recorded draws and scheduler picks instead of from the seed, then shrinks them: fewer steps, an earlier crash, fewer switches between Neovims, smaller amounts.
- A shrunk run still replays alone, and fails with the same check as the original.
- Tests and test tooling only.

**Breaks or can't be undone:** nothing.

**Not in this epic:** recording a run's draws as a tape, in the fuzzing epic, which this epic builds on; more seeds, quickfix-review-nvim-91zq.

**My choices, unconfirmed:** none yet.

## Subtasks, in order

| Bean | What | Blocked by |
|---|---|---|
| quickfix-review-nvim-0xi3 | Reduce failing tapes and save a replayable minimal case | quickfix-review-nvim-b2in |
