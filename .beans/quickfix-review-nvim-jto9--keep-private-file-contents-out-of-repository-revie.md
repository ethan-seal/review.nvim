---
# quickfix-review-nvim-jto9
title: Keep private file contents out of repository reviews
status: todo
type: epic
priority: normal
created_at: 2026-11-21T14:31:33Z
updated_at: 2026-11-22T01:40:51Z
---

## Review

**Decision: keep files that Git ignores or that sit outside the repository out of new repository review data.**

## Subtasks

| Bean | Scope | Workable after |
|---|---|---|
| quickfix-review-nvim-tsfm | Check file eligibility when adding a comment | No dependency |
| quickfix-review-nvim-misy | Share snapshot capture across add, save and re-anchor | No dependency |
| quickfix-review-nvim-25nl | Skip snapshots on save and re-anchor when a file is ineligible | quickfix-review-nvim-tsfm, quickfix-review-nvim-misy |
| quickfix-review-nvim-fm32 | Check the journal before adopting it into a repository | quickfix-review-nvim-tsfm, quickfix-review-nvim-25nl |
| quickfix-review-nvim-rl68 | Copy only snapshots referenced by adopted events | No dependency |

## Acceptance

- Add, save and re-anchor use the same Git eligibility rule for repository reviews.
- Adoption checks the copied journal and only copies snapshots referenced by its events.
- Existing review data is left in place.
