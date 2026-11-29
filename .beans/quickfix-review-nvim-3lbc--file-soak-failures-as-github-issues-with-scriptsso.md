---
# quickfix-review-nvim-3lbc
title: File soak failures as GitHub issues with scripts/soak-report.sh
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:46:03Z
updated_at: 2026-11-29T20:51:03Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-91zq
---

## Review

**Decision: `scripts/soak-report.sh` turns a soak's failures into GitHub issues: one open issue per failing check, with a comment for each new failure.**
- Alerting through issues, so a failure found unattended reaches you as a GitHub notification.

| Situation | What you'll see |
|---|---|
| A seeded check fails and has no open `soak-failure` issue | a new issue `Soak failure: <check>` with the failure text, `QFR_SEED=<n> scripts/test.sh <file>`, the commit, and where the soak ran (a run link or a server unit name) |
| The same check fails again while its issue is open | a comment on that issue, not a second issue |
| A test file fails with no seed (a coverage check, a load error) | the same, titled `Soak failure: <file>`, with `QFR_SEED_START=<s> QFR_SEEDS=<n> scripts/test.sh <file>` |
| `gh` cannot reach GitHub or is refused | `soak-report: could not file <failure file>: <gh's error>`, exit 1 |

**Breaks or can't be undone:** nothing.

**Not in this bean:** where it runs, quickfix-review-nvim-1iip and quickfix-review-nvim-8az7.

**My choices, unconfirmed:** the label `soak-failure`; the title names the check, the `gen.check` name, without the longer test name; the body holds the failure text cut to its first 300 lines.

**Background.** `scripts/soak.sh` (quickfix-review-nvim-91zq) leaves each failing block's whole test output in `<out>/failures/`, its first line naming the test file and the block's seeds. In that output, a seeded failure is the line `  [FAIL] <test>: <check>: failed on seed <n> (QFR_SEED=<n> replays it)` [E1][E2]. A test file can hold several checks, so one output can hold several such lines.

## The edit

### Commit 1: File an issue for each soak failure

`scripts/soak-report.sh <out> <where>` reads every file in `<out>/failures/`.
- Each `failed on seed` line is one failure, keyed by its check name. A file whose `[FAIL]` or `ERROR:` lines carry no seed is one failure keyed by the test file.
- For each failure it comments on the open issue labelled `soak-failure` with that title, or opens one, creating the label if missing. The body holds the failure text, the replay command built from the first line's file and the seed or block, the commit (`git rev-parse HEAD`), and `<where>`.
- It talks to GitHub only through `gh`, with the token in `GH_TOKEN`. Its header comment says the token needs only Issues: read and write on this repo [E3]. A `gh` failure prints the file it could not file and makes the exit non-zero, after trying the rest.

## Verify

### Tests

```sh
bash -n scripts/soak-report.sh
```
→ exit 0

### Manual

- [ ] (commit 1) With a fake `gh` on `PATH` that logs its arguments: a failure file with two `failed on seed` lines of different checks opens two issues. A second file for one of them only comments. A file with a coverage failure and no seed opens one issue titled by its file. A fake that fails makes the script exit 1, naming the file.

---

## Evidence

### Code

**E1.** `test/gen_journal.lua` `M.check` raises `<name>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps, then the error.

**E2.** `test/assertions.lua` `run_test` prints a failure as `  [FAIL] <test name>: <error>`.

### Outside

**E3.** GitHub docs, read 2026-11-29: a fine-grained token needs "Issues: read and write" to create issues and comments (https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens), and `permissions: issues: write` gives `GITHUB_TOKEN` the same (https://docs.github.com/en/actions/tutorials/authenticate-with-github_token).
