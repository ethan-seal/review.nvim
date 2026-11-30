---
# quickfix-review-nvim-2upo
title: Write comments and replies in the edit float
status: completed
type: epic
priority: normal
created_at: 2026-11-28T21:10:59Z
updated_at: 2026-11-30T03:22:24Z
---

## Review

**Decision: write new comments and replies in the same float that `:ReviewEdit` uses, not on the command line.**

- One float for every text you type into a review: `<CR>` or `:w` saves, `q`/`<Esc>` cancels, and you can leave it to read or change the code and come back.
- Text you typed is never lost: a closed float or a failed save keeps it in register `"` with a warning.
- Switched over one command at a time. `:ReviewEdit` first, then new comments, then `:ReviewReply`, which is new. Nothing else changes.

**Breaks or can't be undone:** nothing. The command-line prompt for a new comment goes away once its float lands; `require('review').add_comment` gets an optional text argument that adds the comment at once, with no float; mappings that call it without text open the float instead of the prompt.

**Not in this epic:** refusing comments on git-ignored files (quickfix-review-nvim-tsfm, in quickfix-review-nvim-jto9); approving only a comment you have read (quickfix-review-nvim-gpja), `:ReviewReply` touches that only because a reply withdraws your approval of the comment.

**My choices, unconfirmed:** the order below, one task per command, with stopping on a git failure before you type as its own task because the float leaves the code editable.

## Subtasks, in order

| Bean | Scope | Workable after |
|---|---|---|
| quickfix-review-nvim-hfo3 | Get the `:ReviewEdit` float ready for new comments and replies to share (no visible change) | No dependency |
| quickfix-review-nvim-9cgd | Keep the text of a closed `:ReviewEdit` float | quickfix-review-nvim-hfo3 |
| quickfix-review-nvim-f0lq | Stop before you type if git fails, and keep the commented lines as they were when you started the comment | quickfix-review-nvim-misy (in quickfix-review-nvim-jto9) |
| quickfix-review-nvim-1hyn | Add `:ReviewReply` | quickfix-review-nvim-9cgd |
| quickfix-review-nvim-q7f6 | Type a new comment in the float | quickfix-review-nvim-9cgd, quickfix-review-nvim-f0lq |

## Acceptance

- `:ReviewEdit`, a new comment and `:ReviewReply` all use the one float, with the same keys.
- A cancelled or failed save leaves the text in register `"` and warns.
- A comment added from the float points at the lines as they were when you started it.
- `scripts/test.sh` → exit 0.
