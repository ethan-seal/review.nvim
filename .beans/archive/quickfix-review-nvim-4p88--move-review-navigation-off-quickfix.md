---
# quickfix-review-nvim-4p88
title: Move review navigation off quickfix
status: completed
type: epic
priority: normal
created_at: 2026-11-21T14:31:33Z
updated_at: 2026-11-22T19:48:21Z
---

## Review

**Decision.** Open the review and the trash in Telescope.

## Subtasks

| Bean | Scope | Workable after |
|---|---|---|
| quickfix-review-nvim-kkg3 | Open comments directly in Telescope | No dependency |
| quickfix-review-nvim-kq67 | Switch the review commands and keys to Telescope | quickfix-review-nvim-kkg3 |
| quickfix-review-nvim-grjr | Open and refresh the trash picker | quickfix-review-nvim-kkg3 |
| quickfix-review-nvim-gerq | Remove the old quickfix lists, watcher and option | quickfix-review-nvim-kq67, quickfix-review-nvim-grjr |

## Acceptance

- The review picker opens, edits and deletes comments by ID. The trash picker restores by ID and updates on sync.
- Review commands leave quickfix and location lists alone. The preview still opens from review commands and closes when you leave.
