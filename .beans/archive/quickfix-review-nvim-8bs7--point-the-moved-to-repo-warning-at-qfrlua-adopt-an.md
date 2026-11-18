---
# quickfix-review-nvim-8bs7
title: Point the moved-to-repo warning at qfr.lua adopt and remove :ReviewAdopt
status: completed
type: task
priority: normal
created_at: 2026-11-14T19:21:22Z
updated_at: 2026-11-18T00:59:02Z
parent: quickfix-review-nvim-e143
blocked_by:
    - quickfix-review-nvim-js0e
    - quickfix-review-nvim-wjpk
---

## Review

**Decision: the moved-to-repo warning and the bulk adopt script use the command-line adopt, and the editor command and its Lua function are removed.**
- Removed: `:ReviewAdopt` and `require('quickfix-review').adopt()`; `qfr.lua adopt` is the one way to adopt.
- The warning gives a command that can be pasted into a shell from the project root.
- `scripts/adopt-stdpath.lua` adopts as it does today.
- What adopt copies and when it refuses do not change.

| Situation | What you'll see |
|---|---|
| opening a git project that has an old stdpath review | `this project's review is now kept in <dir>; run  nvim --clean -l <plugin>/scripts/qfr.lua adopt <old dir>  from the project before adding comments here to bring over the N comment(s) in the old location`, both paths shell-quoted |
| the same, when the old review is from before the journal | `this project's review is now kept in <dir>; the old review at <path> is from a version before the v3 journal (or can't be read), which qfr.lua adopt can't bring over; it is left as it is` |
| `:ReviewAdopt <dir>` | `E492: Not an editor command: ReviewAdopt <dir>` |

**Breaks or can't be undone:** `:ReviewAdopt` and `require('quickfix-review').adopt()` stop existing; a user's mapping or script that calls them breaks.

**Not in this bean:** the `qfr.lua adopt` command and its messages (quickfix-review-nvim-js0e); taking an in-repo source's real locks (quickfix-review-nvim-wjpk)

**My choices, unconfirmed:** the warning's wording above, with two spaces around the command so it stands apart from the sentence, and `from the project` added.

**Background.** The warning is built by `moved_to_repo` in `lua/quickfix-review/store/migrate.lua` [E3]. `:ReviewAdopt` (`plugin/quickfix-review.lua`) calls `M.adopt` in `lua/quickfix-review/init.lua`, which calls `M.adopt` in `lua/quickfix-review/store.lua` [E1][E2]. `scripts/adopt-stdpath.lua` calls that last wrapper in a child Neovim [E5].

## The edit

### Commit 1: Point the moved-to-repo warning at qfr.lua adopt

The warning becomes a shell command instead of an editor command.

- `moved_to_repo` builds the two messages in the table [E3].
- `<plugin>` is the plugin's root, derived from the module's own source path as `scripts/qfr.lua` derives it [E4], never a fixed or plugin-manager-specific path.
- `<plugin>/scripts/qfr.lua` and `<old dir>` are each quoted with `vim.fn.shellescape`.
- The comments in `migrate.lua` that name `:ReviewAdopt` name `qfr.lua adopt`.

### Commit 2: Adopt through qfr.lua adopt in scripts/adopt-stdpath.lua

The script's child process becomes the CLI command.

- Its `adopt(root, old)` runs `nvim --clean -l <plugin>/scripts/qfr.lua adopt <old>` with `cwd = root` and still returns `ok, message` [E5]; the message now arrives on stderr.
- What the script prints and its exit codes do not change. Its header comments name `qfr.lua adopt`.

### Commit 3: Call store/adopt.lua directly in the adopt tests

The tests stop depending on the command and the two wrappers, and pass against the code as it is.

- Every `:ReviewAdopt`, `qf.adopt` and `store.adopt` call in `test/test_storage_dir.lua` [E8] calls `require('quickfix-review.store.adopt').adopt`, followed by a full sync where the test asserts on the loaded review.
- An assertion on the message text (`Adopted`, `Not adopting`) becomes one on the returned ok and reason; `test/test_cli.lua` covers the messages.

### Commit 4: Remove :ReviewAdopt and require('quickfix-review').adopt()

- `plugin/quickfix-review.lua` loses the command, `lua/quickfix-review/init.lua` its `M.adopt` [E2].
- `lua/quickfix-review/store.lua` loses `M.adopt` and its `require` of `store.adopt` [E1], so `adopt.lua` loads only when the CLI asks for it.
- Comments naming `:ReviewAdopt` (the header of `store/adopt.lua`, those in the tests) name `qfr.lua adopt`.

## Verify

### Tests

the setup and adopt tests pass.
```sh
scripts/test.sh test/test_setup.lua test/test_storage_dir.lua
```
→ exit 0

the whole suite still passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) `test/test_storage_dir.lua`: the warning names `qfr.lua adopt` and the old dir, replacing the `:ReviewAdopt` assertion [E7]; with a plugin path and an old dir that each contain a space, both are shell-quoted. The pre-journal warning names `qfr.lua adopt`.
- [ ] (commit 3) `test/test_storage_dir.lua`: every adopt test passes through `store/adopt.lua` alone, and each still asserts what it asserted about the copied review.
- [ ] (commit 4) `test/test_setup.lua`: `vim.fn.exists(':ReviewAdopt') == 0`, replacing the assertions that it exists and needs an argument [E6].

### Manual

- [ ] `nvim --clean -l scripts/adopt-stdpath.lua --dry-run` still lists candidates, and a real run on a scratch `$HOME` copy still adopts. Not a test because it scans a home directory and spawns a Neovim for every project it finds.
- [ ] Open a git project that has an old stdpath review, paste the warning's command into a shell from the project root, and check it adopts; repeat with a plugin path and an old dir that each contain a space. Not a test because it checks that a real shell accepts the pasted text.
- [ ] Restore the old warning text in `migrate.lua` and run `scripts/test.sh test/test_storage_dir.lua` → the commit 1 test fails; undo. Not a test because it needs a temporary edit to the code under test.

### Code review

nothing in the code, docs or tests names the removed command or wrappers except the negative assertion in `test/test_setup.lua`.
```sh
grep -rnE "ReviewAdopt|quickfix-review'\)\.adopt|quickfix-review\.adopt\(|\bstore\.adopt\(|\bqf\.adopt\(" lua plugin doc README.md docs scripts test
```
→ 1 lines

`lua/quickfix-review/store.lua` no longer loads adopt.lua.
```sh
grep -c "store.adopt" lua/quickfix-review/store.lua
```
→ prints `0`

## Other steps

- [ ] (commit 1) Docs: where `README.md` ("Reviews from before the move into the repo") and `doc/quickfix-review.txt` (the stdpath-review paragraph) describe the warning, they name `qfr.lua adopt` as what it tells you to run.
- [ ] (commit 4) Docs: every remaining `:ReviewAdopt` mention in `README.md`, `doc/quickfix-review.txt` and `docs/journal.md` becomes `qfr.lua adopt`; the README's command table row and the help's `*:ReviewAdopt*` and `*quickfix-review.adopt()*` entries go. Regenerate `doc/tags`, which loses its two adopt tags [E9].

## Do not

- Do not touch the `rebase` event writer or its readers (`reduce.lua`, `record.resolve_filename`, `history_view.lua`): journals that were already adopted must keep resolving old absolute paths.
- Do not drop a test while rewriting the adopt calls in `test/test_storage_dir.lua`: only the message check moves to the returned values.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` requires `quickfix-review.store.adopt` at the top of the file, and its `M.adopt(dir)` wraps `adopt.adopt` with a full sync and the outcome message.

**E2.** `lua/quickfix-review/init.lua` `M.adopt(dir)` calls `store.adopt` and reports the message with `vim.notify`; `plugin/quickfix-review.lua` defines `ReviewAdopt`, which calls it.

**E3.** `lua/quickfix-review/store/migrate.lua` `moved_to_repo` builds one of two messages, each naming `:ReviewAdopt` (`run :ReviewAdopt <old dir> before adding comments here…`, and `…which :ReviewAdopt can't bring over…` when the old journal cannot be replayed), and shows it once per session per root.

**E4.** `scripts/qfr.lua` finds the plugin root from `debug.getinfo(1, 'S').source`: the resolved path of the file, two directories up.

**E5.** `scripts/adopt-stdpath.lua` `adopt(root, old)` runs a headless child Neovim in `root` that calls `require('quickfix-review.store').adopt(old)`, writes the message to stdout and exits 0 or 1; it returns `ok, message`.

**E6.** `test/test_setup.lua` asserts that `vim.fn.exists(':ReviewAdopt')` is 2 and that `:ReviewAdopt` with no argument fails.

**E7.** `test/test_storage_dir.lua`, in "a review left in stdpath gets one notice and no import…", asserts that the warning contains `:ReviewAdopt <old dir>`.

### Lists

**E8.** `test/test_storage_dir.lua` adopts through the command or a wrapper on 15 lines.
```sh
grep -cE "vim\.cmd\('ReviewAdopt|\bqf\.adopt\(|\bstore\.adopt\(" test/test_storage_dir.lua
```
→ prints `15`

**E9.** `doc/tags` has exactly two adopt tags.
```sh
grep -ci "adopt" doc/tags
```
→ prints `2`
