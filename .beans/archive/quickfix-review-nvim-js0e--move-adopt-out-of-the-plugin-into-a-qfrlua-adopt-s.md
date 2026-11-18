---
# quickfix-review-nvim-js0e
title: Add a qfr.lua adopt subcommand
status: completed
type: task
priority: normal
created_at: 2026-11-08T05:17:14Z
updated_at: 2026-11-18T00:39:44Z
parent: quickfix-review-nvim-e143
blocked_by:
    - quickfix-review-nvim-45i7
---

## Review

**Decision: the outside-Neovim script gains an adopt command, which copies another directory's review into the current project.**
- `qfr.lua adopt <dir>`, run from the project, does what `:ReviewAdopt <dir>` does; its message goes to stderr and stdout stays empty.
- `:ReviewAdopt` and the moved-to-repo warning stay as they are.
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| `nvim --clean -l scripts/qfr.lua adopt <old dir>` from a project with no review | the review is copied; `Adopted the review in <old dir>: N comments (M segments copied to <events dir>)` on stderr; exit 0 |
| `qfr.lua adopt` with no dir, an empty one, or an extra argument | the usage on stderr; exit 2 |
| `qfr.lua adopt <dir>` when adopt refuses (the project already has a review, `<dir>` holds none) | `Not adopting <dir>: <reason>` on stderr; exit 1; both dirs unchanged |
| the review is copied but cannot then be loaded | `Adopted <dir>, but could not load it: <error>` on stderr; exit 1 |

**Breaks or can't be undone:** nothing (a command is added)

**Not in this bean:** pointing the moved-to-repo warning and `scripts/adopt-stdpath.lua` at the command, and removing `:ReviewAdopt` (quickfix-review-nvim-8bs7); taking an in-repo source's real locks (quickfix-review-nvim-wjpk); the help's `qfr.lua` section, which the help lacks today [E7] (quickfix-review-nvim-45i7)

**My choices, unconfirmed:** the three messages are the text `:ReviewAdopt` shows, without its `quickfix-review: ` prefix, which the other `qfr.lua` errors carry; an extra argument is a usage error.

**Background.** The copy is `M.adopt(old_dir)` in `lua/quickfix-review/store/adopt.lua` [E1]. `M.adopt` in `lua/quickfix-review/store.lua` wraps it with the load and the message [E2], and `:ReviewAdopt` reaches that wrapper. The CLI is `M.main` in `lua/quickfix-review/cli.lua`, run by `scripts/qfr.lua`; it has no adopt command [E4].

## The edit

### Commit 1: Add qfr.lua adopt

A new CLI command that does what the `store.lua` wrapper does [E2]: the copy, the load, and the report.

- `adopt <dir>` in `lua/quickfix-review/cli.lua` copies with `require('quickfix-review.store.adopt').adopt(dir)`, then loads with a full sync. It does not call the `store.lua` wrapper, which quickfix-review-nvim-8bs7 deletes.
- It builds the three messages in the table, `N` being the comments the loaded review holds, `M` the segment count the copy returned [E1] and `<events dir>` the current review's.
- The message goes to stderr. Exit 0 on success, 1 on a refusal or a failed load.
- `M.main` accepts `adopt` with exactly one non-empty argument; any other form falls to the usage and exit 2, as for the other commands [E3].
- `USAGE` gains `  adopt <dir>         copy the review in <dir> into the current project`, and the header comment lists the command.

## Verify

### Tests

the CLI tests pass.
```sh
scripts/test.sh test/test_cli.lua
```
→ exit 0

the whole suite still passes.
```sh
scripts/test.sh
```
→ exit 0

In `test/test_cli.lua`:

- [ ] (commit 1) adopt a moved review: `adopt <old dir>` from a project with no review → exit 0, `Adopted the review in` on stderr, stdout empty, and a later `export` lists the old dir's comments.
- [ ] (commit 1) adopt usage: `adopt`, `adopt ''` and `adopt a b` → each exits 2 with the usage on stderr and nothing on stdout (in the existing usage-error test [E5]).
- [ ] (commit 1) adopt refuses: `adopt <old dir>` into a project that already has a comment → exit 1, `Not adopting` on stderr, stdout empty, and both dirs byte-identical afterwards.

### Manual

- [ ] Make the command return 0 after a refusal and run `scripts/test.sh test/test_cli.lua` → the refusal test fails; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

`lua/quickfix-review/cli.lua` lists adopt in its usage.
```sh
grep -cF "'  adopt <dir>" lua/quickfix-review/cli.lua
```
→ prints `1`

- A failed load after the copy prints `Adopted <dir>, but could not load it: <error>` and exits 1.
- The three messages match the ones `lua/quickfix-review/store.lua` builds, word for word.
- `:ReviewAdopt` and the warning are untouched, and the tests of them in `test/test_storage_dir.lua` pass unchanged.

## Other steps

- [ ] (commit 1) Docs: the outside-Neovim block of `README.md` gains the `qfr.lua adopt <dir>` line after its three command lines [E6] and an `adopt <dir>` bullet (copies the review in `<dir>` into this project, which must have none yet; the message is on stderr). In `doc/quickfix-review.txt`, `adopt` joins the `qfr.lua` section. Regenerate `doc/tags` if a tag was added.

## Do not

- Do not print the message to stdout: `qfr.lua` keeps stdout for results, and a caller parsing it would read the message as one.
- Do not copy `adopt.lua`'s locking or refusal checks into the CLI: a second copy would drift from the one a running Neovim uses.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` `M.adopt(old_dir)` returns true and the number of segments copied, or false and a reason; it does not sync.

**E2.** `lua/quickfix-review/store.lua` `M.adopt(dir)` does, in order:
1. calls `adopt.adopt(dir)`, returning `Not adopting <dir>: <reason>` when it fails;
2. runs `sync.sync({ full = true })`, returning `Adopted <dir>, but could not load it: <err>` when that fails;
3. returns `Adopted the review in <dir>: N comments (M segments copied to <events dir>)`, with N from `view.comments()` and the dir from `location.resolve().events`.

**E3.** `lua/quickfix-review/cli.lua` `M.main` sends `vim.notify` and `print` to stderr, and writes `USAGE` to stderr and returns 2 for any command line that matches no command.

### Lists

**E4.** `lua/quickfix-review/cli.lua` has no adopt command.
```sh
grep -c "adopt" lua/quickfix-review/cli.lua
```
→ prints `0`

**E5.** `test/test_cli.lua` has one usage-error test.
```sh
grep -cF "usage errors exit 2 with usage on stderr" test/test_cli.lua
```
→ prints `1`

**E6.** `README.md` shows three qfr.lua command lines.
```sh
grep -c "scripts/qfr.lua [a-z]" README.md
```
→ prints `3`

**E7.** `doc/quickfix-review.txt` does not mention qfr.lua.
```sh
grep -c "qfr.lua" doc/quickfix-review.txt
```
→ prints `0`
