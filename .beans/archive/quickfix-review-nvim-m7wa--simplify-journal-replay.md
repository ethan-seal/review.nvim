---
# quickfix-review-nvim-m7wa
title: Simplify journal replay
status: completed
type: epic
priority: normal
created_at: 2026-11-21T14:31:33Z
updated_at: 2026-11-22T14:39:24Z
---

## Review

**Decision: load from the journal and retain the full trash.**

## Subtasks

| Bean | Scope | Workable after |
|---|---|---|
| quickfix-review-nvim-njq9 | Replay from segment 1 and retire checkpoints | quickfix-review-nvim-wjw4 |
| quickfix-review-nvim-umdp | Stop automatic imports from legacy files | quickfix-review-nvim-njq9 |
| quickfix-review-nvim-bjt8 | Skip historical import events after separate approval | quickfix-review-nvim-umdp |
| quickfix-review-nvim-t8gw | Keep all deleted comments restorable | quickfix-review-nvim-njq9 |

## Acceptance

- The plugin replays journal segments without checkpoints and stops importing legacy files.
- Every deleted or cleared comment remains restorable after reload.

Dropping records from old import events is a separate approval because it changes what users see in existing reviews.
