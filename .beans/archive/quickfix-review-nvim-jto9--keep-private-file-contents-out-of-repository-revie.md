---
# quickfix-review-nvim-jto9
title: Keep private file contents out of repository reviews
status: completed
type: epic
priority: normal
created_at: 2026-11-21T14:31:33Z
updated_at: 2026-11-29T03:40:49Z
---

## Review

**Decision: keep files that Git ignores or that sit outside the repository out of new repository review data.**

## Subtasks

| Bean | Scope | Workable after |
|---|---|---|
| quickfix-review-nvim-tsfm | Refuse a new comment on a file Git ignores or that is outside the repository | No dependency |
| quickfix-review-nvim-misy | Copy files into snapshots/ the same way when you add a comment, save a file or run `:ReviewReanchor` (no visible change) | No dependency |
| quickfix-review-nvim-25nl | Save and `:ReviewReanchor` copy no file that Git ignores or that is outside the repository | quickfix-review-nvim-tsfm, quickfix-review-nvim-misy |
| quickfix-review-nvim-fm32 | `qfr.lua adopt` into a repository refuses a review with a comment on a file Git ignores or that is outside the repository, naming the file | quickfix-review-nvim-tsfm, quickfix-review-nvim-25nl |
| quickfix-review-nvim-rl68 | `qfr.lua adopt` copies only the snapshots that the adopted comments use | No dependency |

## Acceptance

- Adding a comment, saving a file and `:ReviewReanchor` all apply the same test, whether Git ignores the file or it is outside the repository, to reviews stored in the repository.
- `qfr.lua adopt` into a repository refuses such a review, and copies only the snapshots that the adopted comments use.
- Existing review data is left in place.
