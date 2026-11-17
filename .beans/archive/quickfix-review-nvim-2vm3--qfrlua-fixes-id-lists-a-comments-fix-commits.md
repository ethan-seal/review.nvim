---
# quickfix-review-nvim-2vm3
title: qfr.lua fixes <id> lists a comment's fix commits
status: completed
type: feature
priority: normal
created_at: 2026-11-14T16:46:35Z
updated_at: 2026-11-17T16:35:26Z
parent: quickfix-review-nvim-zimx
blocked_by:
    - quickfix-review-nvim-k62w
    - quickfix-review-nvim-45i7
---

## Review

**Decision: a new `fixes` command for tools outside Neovim prints a comment's fix commits as JSON.**
- The command is `qfr.lua fixes <id>`.
- The documented agent workflow gains one step: commit the fix with one `Review-Comment: <id>` trailer per comment it answers, then reply `Done: …`.
- Nothing else changes: the other `qfr.lua` commands print what they print today.

| Situation | What you'll see |
|---|---|
| `qfr.lua fixes <id>` for a comment with fix commits | a JSON array of `{ sha, subject, ids }`, newest first; exit 0 |
| a comment with no fix commit | `[]`; exit 0 |
| an id no live comment has, or the lookup fails | nothing on stdout; on stderr `quickfix-review: no comment with id <id>`, or `quickfix-review: could not look up fixes: git log failed`; exit 1 |
| `qfr.lua fixes` with no id, or an empty one | the usage on stderr; exit 2 |

**Breaks or can't be undone:** nothing

**Not in this bean:** finding the commits from their trailers (quickfix-review-nvim-k62w); `:ReviewFix` in the editor (quickfix-review-nvim-b841); the rest of the agent workflow and the help's `qfr.lua` section (quickfix-review-nvim-45i7)

**My choices, unconfirmed:** the two stderr messages: the unknown-id one is what `respond` prints today [E2], the lookup one matches `:ReviewFix`'s warning.

**Background.** A tool outside Neovim cannot list a comment's fixes, and the agent workflow in `README.md` does not tell the agent to name the comments in its commit. The CLI is `lua/quickfix-review/cli.lua`; its `README.md` section is "Using a review from outside Neovim" [E5].

## The edit

### Commit 1: Add qfr.lua fixes to list a comment's fix commits

`fixes <id>` is one more read-only `qfr.lua` command: a comment id in, a JSON array on stdout out.

- **Where it hooks in**: dispatched in `main` beside the other commands, with their argument checks: exactly one non-empty argument, else the usage and exit 2 [E3]. It is added to `USAGE` and the header comment.
- It syncs first and fails as `export` does on a sync error [E1], looks the comment up with `store.get` [E4], and calls `fixes.commits(id, { since = <the comment's created_at> - 86400 })`.
- It prints the commits through the array writer `export` uses, so an empty list is `[]`.
- The two failures and their messages are the table's third row. Nothing but the array goes to stdout.

## Verify

### Tests

The CLI tests.
```sh
scripts/test.sh test/test_cli.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

In `test/test_cli.lua`, with repos built with no user or system git config, as the file's own git helper does.

- [ ] (commit 1) one fix: a commit with `Review-Comment: <id>` → `fixes <id>` prints a JSON array of one object with the commit's `sha`, `subject` and `ids`, and exits 0.
- [ ] (commit 1) no fix: a comment no commit names → prints `[]` and exits 0.
- [ ] (commit 1) unknown id: `fixes <unknown id>` → exits 1, stderr holds `quickfix-review: no comment with id <unknown id>`, stdout is empty.
- [ ] (commit 1) lookup fails: `fixes <id>` with the review's root outside any git repo → exits 1, stderr holds `quickfix-review: could not look up fixes: git log failed`, stdout is empty.
- [ ] (commit 1) no id: `fixes` alone, and `fixes ''` → exits 2 and prints the usage on stderr.

### Manual

- [ ] (commit 1) Remove the `store.get` check locally and run `scripts/test.sh test/test_cli.lua` → the unknown-id test fails; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

(commit 1) `lua/quickfix-review/cli.lua` lists `fixes` in its usage.
```sh
grep -cF "'  fixes <id>" lua/quickfix-review/cli.lua
```
→ prints `1`

(commit 1) `README.md` documents the trailer.
```sh
grep -qF "Review-Comment: <id>" README.md
```
→ exit 0

- The README's agent workflow puts the trailer step before the `Done` reply.

## Other steps

- [ ] (commit 1) Docs, in the `README.md` section on using a review from outside Neovim [E5] and the same in the `qfr.lua` section of `doc/quickfix-review.txt`: a `fixes <id>` entry; the trailer format (both multi-id forms, copied from the header of `lua/quickfix-review/fixes.lua`); and the workflow step: commit the fix with one `Review-Comment: <id>` trailer per comment it answers, in the last paragraph of the message (where git reads trailers), then `respond <id> 'Done: …'`.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/cli.lua` `export` calls `require('quickfix-review.store.sync').sync()` before reading; on an error it prints `quickfix-review: could not read the review: <err>` to stderr and returns 1.

**E2.** `lua/quickfix-review/cli.lua` `respond` prints `quickfix-review: no comment with id <id>` to stderr and returns 1 when the store reports the id missing.

**E3.** `lua/quickfix-review/cli.lua` `main` matches each command on its name and argument count, `respond` also requiring non-empty arguments; anything unmatched prints `USAGE` to stderr and returns 2.

**E4.** `lua/quickfix-review/store.lua` `get(id)` returns the live comment with that id, or nil.

**E5.** `README.md` has the section `### Using a review from outside Neovim`, with one bullet per `qfr.lua` command.
