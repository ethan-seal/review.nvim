---
# quickfix-review-nvim-bjt8
title: Stop loading comments from historical import events
status: completed
type: feature
priority: normal
created_at: 2026-11-21T14:32:26Z
updated_at: 2026-11-22T14:35:10Z
parent: quickfix-review-nvim-m7wa
blocked_by:
    - quickfix-review-nvim-umdp
---

## Review

**Decision: comments from the one-time import of legacy review files stop appearing. Comments saved through ordinary adds still appear.**

| Situation | What you'll see |
|---|---|
| Open a project with imported comments and comments saved through ordinary adds | Comments present only because of the import disappear. The original import still appears in `:ReviewHistory`. |
| Run `qfr.lua adopt` in a project with only old imports and no later comment changes | Adopt can replace that review. |

**Breaks or can't be undone:** Imported comments also disappear from the trash and from the review opened after adopting an old journal. The original imports stay in the `events/` files. Ending automatic imports is tracked in quickfix-review-nvim-umdp.

**My choices, unconfirmed:** Keep the existing protection against adopting over a cleared review, even if its cleared comments came from an import.

## The edit

### Commit 1: Skip historical imports during replay

After quickfix-review-nvim-njq9 removes checkpoints and quickfix-review-nvim-umdp removes the import writers and read-only view, remove the import reducer and the initial-events argument to `journal.create`. Replay skips imports through the unknown-event path [E1]. Keep the raw journal readable for `:ReviewHistory` and the staged adoption checks in quickfix-review-nvim-fm32. Preserve the target adoption guard for history with delete or clear records, including ones whose imports no longer contribute to replayed trash [E2].

## Verify

### Tests

- [ ] (commit 1) Load a journal with an ordinary add, an old import of two records and a second add. It shows just the two ordinary adds with no notice. Another add and a restart show three.
- [ ] (commit 1) `:ReviewHistory` still contains the raw import event.
- [ ] (commit 1) `qfr.lua adopt` can replace a journal containing only a non-empty import. It still refuses a target where the imported comments were later cleared or deleted.

### Manual

- Temporarily restore `handlers.import` and check that the replay test fails.

## Other steps

- [ ] (commit 1) Update the README, help and journal format notes to describe historical imports and the adopt behavior. Replace import fixtures that only exercise add or indexing.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/reduce.lua` `handlers.import` adds imported records, and `M.apply` returns `unknown op` when an event has no handler. `lua/quickfix-review/store/journal.lua` `apply` goes on.

**E2.** `lua/quickfix-review/store/adopt.lua` `empty_journal` tests replayed live, trashed and removed records. `lua/quickfix-review/reduce.lua` `trash` adds a removal only when the ID is live, so skipping the import also removes the evidence of a later clear from the reduced state.
