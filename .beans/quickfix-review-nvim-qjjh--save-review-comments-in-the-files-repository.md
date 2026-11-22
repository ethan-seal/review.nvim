---
# quickfix-review-nvim-qjjh
title: Save review comments in the file’s repository
status: draft
type: feature
created_at: 2026-11-18T17:11:11Z
updated_at: 2026-11-18T17:11:11Z
---

Save a review comment in the Git repository that owns the file it was added to, even when Neovim was started elsewhere. A single Neovim session can have files from multiple repositories open.

Today the journal follows Neovim’s working directory. Opening a repo file from outside the repo can save a comment under a different project, making it appear missing when the same file is reopened from inside its repo.

Rewrite this draft before implementation. Decide how the review UI and commands should work across repositories, and what to do with comments already saved under another project.
