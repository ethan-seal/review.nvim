---
# quickfix-review-nvim-rqq3
title: Bind review pickers to their opening review
status: completed
type: feature
priority: normal
created_at: 2026-11-29T23:40:29Z
updated_at: 2026-12-01T05:01:25Z
blocked_by:
    - quickfix-review-nvim-phof
---

## Review

**Decision: Keep review pickers on the review they opened, even when the active file changes.**
- `:ReviewList` and `:ReviewTrash` open on the same review as the other review commands.
- Explicit storage settings retain their current behavior.

| Situation with default storage | What you'll see |
|---|---|
| Open a picker from a file in A with cwd in B | It lists A’s comments or trash. From an unnamed buffer, it opens on B instead. |
| While A’s picker is open, switch to B or change cwd | The picker still acts on A and shows only A’s updates. Reopen it to switch reviews. |

**Breaks or can't be undone:** An open picker no longer switches journals on `:cd`.

**Not in this bean:** One-shot command scope (quickfix-review-nvim-phof); a combined picker across reviews (not planned).

**My choices, unconfirmed:** none.

**Background.** `lua/review/init.lua`’s `pick` reads the current review when it builds rows and handles selection [E1]. `trash.lua`’s `pick` refreshes from the current store and checks the row’s journal against it [E2], so changing cwd can change the listed review [E3].

## The edit

### Commit 1: Extract shared picker refresh mechanics

A picker refresh preserves the prompt and selects the nearest surviving row after the completion callback. Share those mechanics without changing scope or selection priorities: list keeps its row fallback; trash still prefers the selected ID [E1][E2].

### Commit 2: Bind ReviewList to its opening review

A list session captures the scope chosen by the whole-review dispatcher. Use **Capture** for rows, previews and actions and **Subscription** for refresh. Leave trash on the cwd path.

### Commit 3: Bind ReviewTrash to its opening review

A trash session uses the same capture and subscription rules for rows, restore and redraw.

## Why it holds

**Property.** The picker acts only on the journal it opened.

```text
open A’s trash → change cwd to B → restore an A row before refresh
only A restores the row; the picker still shows A’s remaining trash
```

- **Capture:** Read rows, compute previews, and dispatch actions or editor writes in the opening scope rather than selecting it again in a callback.
- **Subscription:** While open, the picker keeps its review eligible for background sync and refreshes on changes to that journal. Closing it releases the subscription, and a queued refresh does nothing after close.

## Verify

### Tests

Focused tests after each commit: `scripts/test.sh test/test_storage_dir.lua` → exit 0

Whole suite after each commit: `scripts/test.sh` → exit 0

- [ ] (commit 1) Existing list delete and trash refresh tests keep the same row, prompt and cwd behavior [E1][E2][E3].
- [ ] (commit 2) Replace the cwd picker assertion [E4]: when editing A with cwd in B, `:ReviewList` returns only A’s comments. From an unnamed buffer it lists B’s.
- [ ] (commit 3) Update the open-trash test [E3]: change cwd after opening for A and restore a row before refresh → only A restores it; the next refresh shows A’s remaining rows and closing the picker stops refreshes.

### Manual

- [ ] (commit 2) In actual Telescope, open `:ReviewList` in A, then update A and B from a second Neovim. Refocus the first → only the A update appears; edit or delete a row and verify A changes. This checks the real picker lifecycle, not the test doubles.
- [ ] (commit 2) Temporarily force cwd when opening the list and rerun the focused tests → the list test fails. Restore the edit.

### Code review

- [ ] (commit 3) Check **Capture** and **Subscription** for both pickers, including teardown and scheduled refresh.

## Other steps

- [ ] (commit 2) Document list scope in `./README.md` and `review.txt`; record the property and rules by the scoped picker callbacks.
- [ ] (commit 3) Extend the same docs to cover trash.

---

## Evidence

### Code

**E1.** `lua/review/init.lua` `pick` uses `store.all` in its finder, dispatches actions through `edit` and `navigate`, and selects the nearest row after a delete.

**E2.** `trash.lua` `pick` subscribes to store changes, queues redraws from `store.trash_entries`, checks a selected row’s journal against `store.events_dir`, and refreshes without resetting the prompt.

### Lists

**E3.** `test_storage_dir.lua` expects an open trash picker to switch to B after `:cd`: `grep -cF "b's trash after :cd:" test/test_storage_dir.lua` → prints `1`, after prints `0`

**E4.** `test_storage_dir.lua` expects the picker to list A’s comment again after changing cwd back to A: `grep -cF 'picker lists it again' test/test_storage_dir.lua` → prints `1`, after prints `0`
