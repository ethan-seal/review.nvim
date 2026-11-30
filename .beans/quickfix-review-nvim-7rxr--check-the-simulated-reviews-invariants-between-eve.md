---
# quickfix-review-nvim-7rxr
title: Check the simulated review's invariants between every step
status: draft
type: epic
created_at: 2026-11-29T21:39:56Z
updated_at: 2026-11-29T21:39:56Z
---

## Review

**Decision: Check the simulated review's invariants between every scheduler step, in every seeded run, from outside the simulated Neovims.**
- A check between steps reads the simulated disk and each Neovim's records without making a file call any Neovim waits on, so seeds keep their interleavings.
- Adds the invariants today's runs check only at the end, in one run, or not at all: the lock held by exactly one Neovim, segments that only grow and keep their shape, acknowledged adds and snapshots readable at once, no leaked descriptors, no phantom or duplicate comments, edits and deletes that survive crashes.
- Tests only. The plugin changes only where a check finds a real fault, and that fix is filed first as its own bug.

**Breaks or can't be undone:** nothing.

**Not in this epic:** a Neovim still writing the old review while it is adopted, not planned; more seeds, more Neovims and the fault table, quickfix-review-nvim-ywcj; shrinking a failing seed and searching for one, their own epics.

**My choices, unconfirmed:** none beyond each bean's own.

## Subtasks, in order

| Bean | What | Blocked by |
|---|---|---|
| quickfix-review-nvim-6thq | Between-pick observer and acknowledged-snapshot reads | — |
| quickfix-review-nvim-izpl | Mutual exclusion, lock ownership, whole pid and bounded waits | quickfix-review-nvim-b9m6 |
| quickfix-review-nvim-d14m | Segment shape, immediate add visibility and descriptor cleanup | quickfix-review-nvim-6thq, quickfix-review-nvim-b9m6, quickfix-review-nvim-sssq, quickfix-review-nvim-5imt, quickfix-review-nvim-mjua |
| quickfix-review-nvim-s5r8 | A sync after an acknowledgement sees that add | — |
| quickfix-review-nvim-8bej | Crash runs have no phantom or duplicate comments | quickfix-review-nvim-sssq, quickfix-review-nvim-5imt |
| quickfix-review-nvim-qfe3 | Acknowledged edits, replies and deletes survive crashes | quickfix-review-nvim-sssq, quickfix-review-nvim-5imt |
