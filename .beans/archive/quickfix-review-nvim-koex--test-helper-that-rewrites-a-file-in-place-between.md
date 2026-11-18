---
# quickfix-review-nvim-koex
title: Test helper that rewrites a file in place between two calls, keeping its inode
status: completed
type: task
priority: normal
created_at: 2026-11-15T02:01:47Z
updated_at: 2026-11-18T01:33:11Z
parent: quickfix-review-nvim-xeal
---

## Review

**Decision: add a test helper that rewrites a file in place, keeping its inode, just before a chosen call.**
- A test can then put a rewrite between two reads of the journal on purpose.
- Test code only; the plugin does not change.

| Situation | What you'll see |
|---|---|
| the nth call of the wrapped function on the chosen path | the file holds the new bytes, under the same inode number, when that call starts; the call then runs as usual |
| any other call of the wrapped function | it runs unchanged; no rewrite |
| the test calls `restore()` | the original function is back |
| the file can't be opened or written | the test fails with `rewrite_before: could not rewrite <file>: <err>` |

**Breaks or can't be undone:** nothing

**Not in this bean:** the race tests that use it (quickfix-review-nvim-1cz5, quickfix-review-nvim-et1c, quickfix-review-nvim-wuij).

**My choices, unconfirmed:** the error text `rewrite_before: could not rewrite <file>: <err>`.

**Background.** The journal's read races (a segment rewritten between two reads of it) have no hook to force them, and `test/init.lua` has no helper that does [E1]. `lua/quickfix-review/store/journal.lua` calls its readers through their module tables, so a wrapper installed on one is seen [E2]. A file written in place keeps its inode number and gets a new size, mtime and ctime, which is what a git checkout handed the freed inode number back looks like to the journal's checks.

## The edit

### Commit 1: Add test_helper.rewrite_before

A one-shot wrapper on a module's function that rewrites a file in place just before a chosen call, in `test/init.lua`; its tests go in `test/test_sealing.lua` [E3].

`M.rewrite_before(mod, name, on, file, bytes, nth)` replaces `mod[name]` (a loaded module's function) and returns a handle. `on` is the absolute path whose call triggers the rewrite, `file` the one rewritten, `nth` which call on `on` fires (default 1).

- Only calls whose first argument equals `on` count. The `nth` rewrites `file`, then calls the original; every call returns all the original's results.
- The rewrite replaces the existing file's whole content with `bytes`, shorter or longer, never creating or renaming one.
- A failed rewrite raises the table's error.
- `handle.fired` is true once the rewrite happened; `handle.restore()` puts the original back, twice safely.
- Its comment says to install it after any restart that clears `package.loaded`.

## Verify

### Tests

The helper's tests.
```sh
scripts/test.sh test/test_sealing.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

On a scratch file and a wrapped `segment.read_fd`:

- [ ] (commit 1) fires on the nth call: `nth = 2` → the 1st call reads the old bytes, the 2nd the new ones, the inode number is unchanged, and `fired` is true only after the 2nd call
- [ ] (commit 1) ignores other paths and restores: calls on another file read it unchanged; with `file` different from `on`, a call on `on` finds `file` rewritten; after `restore()`, called twice, `segment.read_fd` is the original function
- [ ] (commit 1) shrinks a file: new bytes shorter than the old → the call reads exactly the new bytes, nothing of the old tail
- [ ] (commit 1) a missing file: `file` does not exist → the call on `on` raises `rewrite_before: could not rewrite <file>`, and `file` still does not exist

### Manual

- [ ] Change the rewrite to write a new file and rename it over the old one, and run `scripts/test.sh test/test_sealing.lua` → "fires on the nth call" fails on the inode number; restore it. Not a test: it needs a temporary edit to the helper under test.

## Do not

- Do not rewrite by writing a new file and renaming it over the old one: the inode number changes, and the race these tests exist for is the one that keeps it.

---

## Evidence

### Lists

**E1.** `test/init.lua` has no `rewrite_before`.
```sh
grep -c "rewrite_before" test/init.lua
```
→ prints `0`

**E2.** `lua/quickfix-review/store/journal.lua` calls `segment.read_fd` through the module table, twice.
```sh
grep -c "segment\.read_fd(" lua/quickfix-review/store/journal.lua
```
→ prints `2`

**E3.** `test/run.lua` runs `test/test_sealing.lua`.
```sh
grep -cF "'test/test_sealing.lua'" test/run.lua
```
→ prints `1`
