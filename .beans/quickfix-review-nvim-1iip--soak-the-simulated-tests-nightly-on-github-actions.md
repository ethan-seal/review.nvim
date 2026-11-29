---
# quickfix-review-nvim-1iip
title: Soak the simulated tests nightly on GitHub Actions and file failures as issues
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:51:36Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-91zq
    - quickfix-review-nvim-3lbc
---

## Review

**Decision: Soak the simulated tests nightly on GitHub Actions for 40 minutes, and file each failure as an issue.**
- Scheduled soak testing in CI. A failing night shows as a red run, which GitHub emails you about, and as a `soak-failure` issue.

| Situation | What you'll see |
|---|---|
| A nightly soak finds no failure | a green `soak` run, and no issue |
| A nightly soak finds a failure | a red run, its `soak-out` artifact, and a new `soak-failure` issue `Soak failure: <check>` (or a comment on the open one) holding the failure, its replay command and a link to the run |
| You dispatch `soak` from the Actions tab with `minutes` | the same run, for that many minutes |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the issue filing, quickfix-review-nvim-3lbc; the server soak, quickfix-review-nvim-8az7; running the regular suite on push, not planned.

**My choices, unconfirmed:**
- The workflow is `.github/workflows/soak.yml`, nightly at 03:17 UTC, 40 minutes by default.
- It installs Neovim 0.12.6, the version the server runs.
- `soak-out` is kept as a run artifact for 14 days.

**Background.** The repo has no GitHub Actions workflow [E1]. `scripts/soak.sh` (quickfix-review-nvim-91zq) exits 1 on any failure.

## The edit

### Commit 1: Run the soak nightly on GitHub Actions

`soak.yml` runs on the schedule and on `workflow_dispatch` with a `minutes` input. Its job checks out the repo, installs Neovim, runs `scripts/soak.sh --minutes <minutes> --jobs $(nproc)`, and uploads `soak-out` whatever the result. When the soak fails, it runs `scripts/soak-report.sh soak-out <run link>`. The job stays red when the soak failed, whatever the report step does. `timeout-minutes` is the soak's minutes plus 20. The workflow's token gets `contents: read` and `issues: write` and nothing more [E2].

## Verify

### Tests

The workflow passes actionlint: `nix run nixpkgs#actionlint -- .github/workflows/soak.yml` → exit 0

### Manual

- [ ] (you, commit 1) Dispatch `soak` with `minutes` 5 on `main`. It goes green, uploads `soak-out` and files no issue.
- [ ] (you, commit 1) Dispatch `soak` with `minutes` 5 on a branch where `log.append` skips its fsync. The run goes red, and an issue `Soak failure: <check>` appears, its replay command failing locally. Dispatch again: one new comment, and the run is still red.

### Code review

- The workflow's token permissions are exactly `contents: read` and `issues: write`.

## Do not

- Do not mark the soak step `continue-on-error`. The report step then decides the run's colour, and a failed report hides a failed soak.

---

## Evidence

### Lists

**E1.** The repo has no GitHub workflow: `test -e .github` → exit 1

### Outside

**E2.** GitHub docs, read 2026-11-29: `permissions: issues: write` lets `GITHUB_TOKEN` create issues and comments (https://docs.github.com/en/actions/tutorials/authenticate-with-github_token).
