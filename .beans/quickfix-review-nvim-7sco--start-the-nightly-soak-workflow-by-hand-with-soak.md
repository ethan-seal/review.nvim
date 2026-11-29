---
# quickfix-review-nvim-7sco
title: Start the nightly soak workflow by hand with soak-remote.sh dispatch
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:46:28Z
updated_at: 2026-11-29T20:51:15Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-8az7
    - quickfix-review-nvim-1iip
---

## Review

**Decision: `scripts/soak-remote.sh dispatch` starts the nightly `soak` workflow on GitHub by hand.**
- One command, `scripts/soak-remote.sh`, starts either a long soak on the server or a soak run on GitHub.

| Situation | What you'll see |
|---|---|
| `scripts/soak-remote.sh dispatch --minutes 60` | `dispatched soak on <branch> for 60 min: <run link>` |
| `gh` is not signed in | gh's own error, exit 1 |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the workflow, quickfix-review-nvim-1iip; the script's server commands, quickfix-review-nvim-8az7.

**My choices, unconfirmed:** `--minutes` defaults to the workflow's 40, and `--ref` to the current branch.

## The edit

### Commit 1: Start the nightly workflow from soak-remote.sh

`dispatch [--minutes N] [--ref R]` runs `gh workflow run soak.yml -f minutes=N --ref R` [E1] on your machine, through your own `gh` sign-in; the `minutes` input is quickfix-review-nvim-1iip's. It then prints the newest `soak` run's link for that ref.

## Verify

### Manual

- [ ] (commit 1) `scripts/soak-remote.sh dispatch --minutes 5` starts a `soak` run on GitHub for the current branch and prints its link.

---

## Evidence

### Outside

**E1.** GitHub CLI manual, `gh workflow run`: `-f, --raw-field` passes a workflow input, and `-r, --ref` names the branch (https://cli.github.com/manual/gh_workflow_run, read 2026-11-29; matches `gh workflow run --help` on the workstation).
