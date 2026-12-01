---
# quickfix-review-nvim-phof
title: Scope one-shot review commands to the invoking file
status: completed
type: feature
priority: normal
created_at: 2026-11-29T23:32:02Z
updated_at: 2026-12-01T04:01:49Z
blocked_by:
    - quickfix-review-nvim-qjjh
---

## Review

**Decision: Use the invoking file’s review for one-shot commands such as clearing or exporting.**
- One invocation reads or changes one review, matching the signs in that file.
- Without a file, use the global working directory. Open pickers, explicit storage settings and `qfr.lua` are unchanged.

| Situation | What you'll see |
|---|---|
| Run a whole-review command from a file in A while cwd points to B | It acts on A’s review only; `:ReviewClear!` prints `Review cleared` and leaves B unchanged [E1]. |
| Run an action without a file | It acts on the global working directory’s review. |

**Breaks or can't be undone:** A command on a file can now act on a different review than the same command run without a file.

**Not in this bean:** Git file routing (quickfix-review-nvim-qjjh); opening and refreshing `:ReviewList` and `:ReviewTrash` (quickfix-review-nvim-rqq3); journal migration (not planned).

**My choices, unconfirmed:** Scope to one review, not a combination of open projects.

**Background.** **How it works: [Where reviews are stored](../README.md#where-reviews-are-stored).** One-shot operations such as `clear_review` and `export_review` currently read or change the implicit cwd review [E1].

## The edit

### Commit 1: Scope one-shot whole-review commands to the invoking file

A one-shot invocation selects a review via the same dispatcher as file operations. Route restore, history, export, clear, summary, load, review-wide navigation, their Lua entry points and ID completion through it. Read history from the scoped location [E3]. Choose the scope before any confirmation or deferred action. Preserve both pickers’ cwd behavior: their actions, including trash restore, must continue to use the picker’s cwd context rather than reselecting via the new entry points [E2].

## Verify

### Tests

Focused tests: `scripts/test.sh test/test_storage_dir.lua` → exit 0

Whole suite: `scripts/test.sh` → exit 0

- [ ] (commit 1) `:ReviewHistory` and ID completion from A while cwd is B see only A; `:ReviewClear!` clears A and leaves B’s journal and sign unchanged. From an unnamed buffer, history and completion still see B.

### Manual

- [ ] (commit 1) Temporarily force cwd routing for one-shot commands and rerun the focused tests → the history and clear case fails. Restore the edit.

## Other steps

- [ ] (commit 1) Document one-shot command scope in `./README.md` and `review.txt`.

---

## Evidence

### Code

**E1.** `lua/review/init.lua` `clear_review` and `export_review` use the implicit store. `clear_review` prints `Review cleared` when `store.clear` succeeds.

**E2.** `lua/review/init.lua` `show_trash` passes `restore_comment` as the restore callback to `trash.pick`.

### Lists

**E3.** `history_view.lua` resolves its initial journal location directly: `grep -cF 'local loc = location.resolve()' lua/review/history_view.lua` → prints `1`, after prints `0`
