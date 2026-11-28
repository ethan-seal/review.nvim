---
# quickfix-review-nvim-f0lq
title: Check git and copy the commented lines before the comment prompt opens
status: draft
type: task
priority: normal
created_at: 2026-11-28T15:00:39Z
updated_at: 2026-11-28T21:10:59Z
parent: quickfix-review-nvim-2upo
blocked_by:
    - quickfix-review-nvim-misy
---

## Review

**Decision: check git and copy the commented lines when you start a comment, before its prompt opens.**
- Fail fast: a git failure or timeout stops the add before you type, not after [E1].
- The commit, diff and code lines saved with the comment are those of the moment you started it. Today they are taken after you press Enter; the prompt blocks editing until then [E1] [E2] [E5].
- Groundwork for typing a new comment in a float (quickfix-review-nvim-q7f6), which leaves the code editable while you type, so anything read at save time could be code you did not comment on. Nothing else changes.

| Situation | What you'll see |
|---|---|
| git fails or runs out of time when you start a comment | `quickfix-review: cannot add a comment here: <git step>: <why>` (ERROR); no prompt opens |
| git works | the prompt opens and the comment is added as today |

**Breaks or can't be undone:** nothing.

**Not in this bean:** sharing snapshot capture across add, save and re-anchor (quickfix-review-nvim-misy, which this builds on).

**My choices, unconfirmed:** the message; no prompt and nothing kept when git fails.

## The edit

### Commit 1: Split storing a snapshot's lines out of context.snapshot_buffer

`context.snapshot_lines(lines)` stores lines as a snapshot and returns what misy's `context.snapshot_buffer` returns; `snapshot_buffer` becomes reading the buffer, then `snapshot_lines`. Nothing behaves differently.

### Commit 2: Read a new comment's lines and context before its prompt

`context.selection(file, start_line, end_line, bufnr)` is the commented lines as you saw them: the buffer's lines, the range and the git context. It returns the selection, or `nil` and `capture`'s reason.

- The buffer is read once: `capture` takes its snippet and modified flag from the selection's read, not from a second read after git runs.
- `add_comment` takes the selection before its prompt. On failure it gives the ERROR above and returns.
- After the prompt, inside `store.with_location` as now: store the selection's lines with `snapshot_lines` (warning the add message on failure, as today), anchor to the selection's range with that snapshot through misy's `context.anchor(start_line, end_line, snap)`, and add with the selection's context.
- The snapshot is stored only when the comment is written; an unwritten one would never be collected [E3].

## Verify

### Tests

```sh
scripts/test.sh test/test_sync.lua test/test_comments.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 2) Each git step that hangs or fails (`with_git_stub`): the ERROR names the step, within 1 s, the prompt is never called, nothing is logged, register `"` is untouched. Rewrites `assert_refused`, the second half of the HEAD-hang test (which expects the next prompt to offer the text), and the parenthesised `(git rev-parse --show-toplevel: ` check in "an add whose repository lookup hangs is refused, and so is the next in that folder".
- [ ] (commit 2) A `vim.fn.input` stub that inserts two lines above the commented line before returning: the comment's anchor holds the line as it was, and the comment shows two lines lower and not outdated [E4].
- [ ] (commit 2) A cancelled prompt on a buffer with content no snapshot holds yet: `snapshots.get` of that content's hash is still nil.

### Manual

- Move the selection back after the prompt and run the inserted-lines test: it fails. Restore it.

---

## Evidence

### Code

**E1.** `edit.lua` `add_comment` calls `context.capture` and `context.anchor` after `prompt_text` (which calls `vim.fn.input`) returns, inside `store.with_location`. On a git failure it keeps the text as the line's draft and in register `"`, and warns at ERROR `quickfix-review: <TYPE> comment was not added (<err>); the text is in register "`.

**E2.** `context.lua` `capture` reads the buffer's snippet and modified flag, then runs git within `CAPTURE_TIMEOUT_MS`, 500.

**E3.** `maintenance.lua`: snapshots are never collected, so one whose event never landed stays as an orphan.

**E4.** `track.lua` `relocate`: when the anchor has a snapshot sha that differs from the current content's and that snapshot loads, it maps the anchor's lines through the diff between them.

### Lists

**E5.** `edit.lua` captures the context itself after the prompt: `grep -c "context.capture(" lua/quickfix-review/edit.lua` → prints `1`, after prints `0`
