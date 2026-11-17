---
# quickfix-review-nvim-b841
title: :ReviewFix opens a comment's fix commit
status: completed
type: feature
priority: normal
created_at: 2026-11-14T16:46:35Z
updated_at: 2026-11-17T16:43:59Z
parent: quickfix-review-nvim-zimx
blocked_by:
    - quickfix-review-nvim-k62w
    - quickfix-review-nvim-1p5m
---

## Review

**Decision: `:ReviewFix` on a comment opens its fix commit as `git show` output in a scratch buffer.**
- No diff plugin is needed.
- The `fix` keymap is off by default, as `reanchor` is.
- With no comment on the cursor line it says what edit says there; with several it first asks `Fix for which comment?`.
- Nothing else changes: fixes are looked up only when you run the command.

| Situation | What you'll see |
|---|---|
| `:ReviewFix` on a comment that one commit names | a split with a read-only `git show --stat --patch` of that commit, in a buffer named `quickfix-review://fix/<short sha>` |
| several commits name it | a picker of `<short sha> <subject>`, newest first; the chosen one opens |
| no commit names it | `no commit names this comment (Review-Comment: <id>)`; no window opens |
| the lookup fails (not a git repo, git fails) | warning `quickfix-review: could not look up fixes: git log failed`; no window opens |

**Breaks or can't be undone:** nothing

**Not in this bean:** finding the commits from their trailers (quickfix-review-nvim-k62w); the cursor-line comment picker (quickfix-review-nvim-1p5m); `qfr.lua fixes` (quickfix-review-nvim-2vm3)

**My choices, unconfirmed:** `<short sha>` is the first 7 characters of the sha.

**Background.** Nothing in the editor uses the fix lookup yet. Commands are defined in `plugin/quickfix-review.lua`, their functions are exposed from `lua/quickfix-review/init.lua`, keymap defaults are in `lua/quickfix-review/config.lua` [E1]. The comment picker is local to `lua/quickfix-review/edit.lua`.

## The edit

### Commit 1: Add :ReviewFix to open a comment's fix commit

`fix` is a cursor command: from the comment on the cursor line to a view of its fix commit.

- **Where it hooks in**: `fix` lives in `lua/quickfix-review/edit.lua`, beside the picker it uses. `init.lua` exposes it as `M.fix`, `:ReviewFix` calls it, and the keymap `fix = false` is mapped only when set, each as for `reanchor` [E1].
- **Which comment**: the picker, with prompt `Fix for which comment?`.
- **Which commits**: `fixes.commits(id, { since = <the comment's created_at> - 86400 })` [E2]. The results are the table's rows: an error is a WARN, an empty list a notify, several go through `vim.ui.select` in the order returned.
- **The view**: a new scratch buffer in a split, holding the lines of `utils.git(root, { 'show', '--stat', '--patch', sha })`, with `buftype=nofile`, `bufhidden=wipe`, `filetype=git`, not modifiable, named as in the table.

## Verify

### Tests

The `:ReviewFix` tests, beside the lookup's.
```sh
scripts/test.sh test/test_fixes.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

Repos are built with no user or system git config, as `git_in` in `test/test_storage_dir.lua` does.

- [ ] (commit 1) one fix: `:ReviewFix` on a comment one commit names → the current buffer is `filetype=git`, `buftype=nofile`, not modifiable, named `quickfix-review://fix/<first 7 of the sha>`, and its text contains the commit's subject.
- [ ] (commit 1) no fix: `:ReviewFix` on a comment no commit names → it notifies `no commit names this comment (Review-Comment: <id>)`, and the window and buffer lists are unchanged.
- [ ] (commit 1) two fixes: two commits name the comment → `vim.ui.select` (stubbed) is given both, newest first, and the chosen sha is the one opened.
- [ ] (commit 1) two comments on the line: the comment picker (stubbed `vim.ui.select`) is titled `Fix for which comment?`, and the chosen comment's id is the one looked up.
- [ ] (commit 1) lookup fails: `:ReviewFix` with the review's root outside any git repo → one WARN `quickfix-review: could not look up fixes: git log failed`, and no window opens.

### Manual

- [ ] (commit 1) Make `fix` open a buffer for an empty list locally and run `scripts/test.sh test/test_fixes.lua` → the no-fix test fails; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

(commit 1) `doc/tags` has the `:ReviewFix` help tag.
```sh
grep -cF ":ReviewFix" doc/tags
```
→ prints `1`

(commit 1) `README.md` has the `:ReviewFix` command row.
```sh
grep -cF "| \`:ReviewFix\` |" README.md
```
→ prints `1`

## Other steps

- [ ] (commit 1) Docs: `doc/quickfix-review.txt` gets `:ReviewFix`, the `fix` keymap and the trailer format (both multi-id forms, copied from the header of `lua/quickfix-review/fixes.lua`); regenerate `doc/tags` (`:helptags doc`) [E3]; add the `:ReviewFix` row to the `README.md` command table and `fix = false` to its keymap listing [E4].

## Do not

- Do not look fixes up when drawing the float, the quickfix list or signs. That is one `git log` per comment on every redraw.
- Do not put the fix list in the quickfix list. The plugin's own review list lives there and would be replaced.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/config.lua` has `reanchor = false` in its keymap defaults; `lua/quickfix-review/init.lua` sets `M.reanchor = navigate.reanchor` and maps `keymaps.reanchor` only when it is set; `plugin/quickfix-review.lua` defines `:ReviewReanchor` as a call to `require('quickfix-review').reanchor()`.

**E2.** `lua/quickfix-review/store/record.lua` `normalize` gives every comment a `created_at` in seconds (`os.time()` when the record has none).

**E3.** `doc/tags` is a checked-in file with one line per help tag, among them `:ReviewReanchor`.

**E4.** `README.md` has a command table with one row per command (`| \`:ReviewReanchor\` | … |`) and a keymap listing with the line `reanchor = false,  -- :ReviewReanchor (not mapped by default)`.
