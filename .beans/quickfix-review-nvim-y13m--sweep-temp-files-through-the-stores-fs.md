---
# quickfix-review-nvim-y13m
title: Sweep temp files through the store's fs
status: todo
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-23T23:10:27Z
updated_at: 2026-11-23T23:34:24Z
parent: quickfix-review-nvim-r0oe
---

## Review

**Refactor: `maintenance.sweep_tmp` lists, stats and removes through `state.fs()`; `file.disk` gains `lstat` and `rmtree`.**

**For:** quickfix-review-nvim-koc9, whose adopt needs `lstat` and `rmtree`; and a sweep a simulated store can run.

**Not in this bean:** the sweep's pid check, which stays `log.pid_alive` (the kernel's process table) though stores have a `pid_alive` service [E3], not planned; crash tests of the sweep, not planned.

**Background**: `sweep_tmp` lists each folder with `uv.fs_scandir`, stats each matched name with `uv.fs_stat`, or `uv.fs_lstat` in `local/tmp`, and removes a file with `os.remove` or an adopt staging folder with `vim.fn.delete(path, 'rf')` [E1]. `file.disk` has `list`, `stat`, `unlink` and `rmdir`, but neither `lstat` nor a recursive remove [E2][E4]. `delete()` removes a symlink itself, not what it points to [E6]. The sweep test in `test/test_snapshots.lua` plants no staging folder [E5]. The sweep reads only names from the listing, stating each match, so it needs no listing with entry types [E1].

## The edit

### Commit 1: Pin the sweep of local/tmp

Tests only, on disk, passing on today's code: see Verify.

### Commit 2: Give file.disk lstat and rmtree

- `lstat(path)` returns what `uv.fs_lstat` does, looked up at each call as the other calls are [E2].
- `rmtree(path)` removes `path` and, for a directory, everything under it, judging each entry by `lstat`, so a symlink is unlinked and its target kept. It carries on past an entry it can't remove, and returns true, or nil, the first error and its name. Built on vim.uv calls inside `file.lua`, as `mkdirp` is.
- `test/sim_fs.lua` gains twins with the same returns. Its `lstat` is its `stat` with a turn of its own, the simulator having no symlinks. Its `rmtree` is made of its own `lstat`, `list`, `unlink` and `rmdir`, so each removal is a separate simulated call.

### Commit 3: Sweep through the store's fs

`sweep_tmp` takes `state.fs()` once and makes every file operation through it: `list` for the listing, a folder `list` fails on skipped as now; `lstat` in `local/tmp`, `stat` elsewhere; `unlink` for a file; `rmtree` for a staging folder. Today's fallback to `stat` when the `lstat` finds nothing is dropped: `stat` can't find what `lstat` missed, short of a race. The names matched and the age stay the same.

## Verify

### Tests

```sh
scripts/test.sh test/test_snapshots.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) In `test/test_snapshots.lua`, an in-repo review on disk with, in `local/tmp`, a dead pid's day-old `events.adopt-<pid>` and `events.replaced-<pid>` folders each holding a file, a live pid's staging folder, and a dead pid's symlink named `events.adopt-<pid>` pointing at a folder outside → the sweep removes the two folders whole; the live pid's folder, the symlink, and the folder it points at stay.
- [ ] (commit 1) `store.sweep_tmp()`, unprotected, on an in-repo review with no `snapshots/` folder → no error, and a dead pid's day-old temps in `events/` and `local/tmp` are removed.
- [ ] (commit 2) `rmtree` on disk of a tree holding a nested folder and a symlink to a folder outside → the tree is gone, the outside folder and its file stay. The same tree in the simulator → gone, the trace showing one unlink or rmdir per entry.
- [ ] (commit 3) A simulated store sweeps, inside its `Store:run`, a review laid out as `sim_fs.LOC` plus a `tmp` folder, the clock moved past an hour → a dead pid's temps and staging folder are removed from the simulator; this Neovim's pid's temp and a recent one stay. The pid check reads the kernel's table, so the dead pid is one `log.pid_alive` says is dead, found as the existing sweep test finds it.

### Manual

- [ ] (commit 3) Pass `file.disk` instead of `state.fs()` in `sweep_tmp` locally → the simulated sweep test fails; restore it.

### Code review

- `rg -n "uv\.fs_|os\.remove|vim\.fn\.delete" lua/quickfix-review/store/maintenance.lua` prints nothing.
- The existing sweep test passes unchanged.

## Do not

- Do not judge entries in `rmtree` with `stat`: a symlinked folder would be followed and the user's files outside the review deleted.
- Do not make the simulated `rmtree` one step: a later kill test could never land mid-removal.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/maintenance.lua` `sweep_tmp`, per folder swept:
1. lists it with `uv.fs_scandir`, reading only each entry's name;
2. for a name of the folder's pattern, stats the path with `uv.fs_lstat` when staging folders may match (`local/tmp`), else `uv.fs_stat`;
3. keeps only a file, or a directory where staging folders may match, older than `TMP_MAX_AGE` whose pid `log.pid_alive` says is dead;
4. removes a directory with `vim.fn.delete(path, 'rf')`, else `os.remove(path)`.

**E2.** `lua/quickfix-review/file.lua` `M.disk` holds stat, open, fstat, read, close, write, fsync, link, unlink, mkdir, rmdir, rename, flock, mkdirp and list; each backed by vim.uv calls `uv.fs_*` inside its body, so a swapped `vim.uv` field is used.

**E3.** `lua/quickfix-review/store/state.lua` gives each store a `pid_alive` service, read with `state.pid_alive`.

### Lists

**E4.** `lua/quickfix-review/file.lua` names neither lstat nor rmtree.
```sh
grep -cE "lstat|rmtree" lua/quickfix-review/file.lua
```
→ prints `0`

**E5.** The sweep test in `test/test_snapshots.lua` plants no adopt staging folder.
```sh
grep -c "events.adopt" test/test_snapshots.lua
```
→ prints `0`

### Outside

**E6.** Neovim 0.12.6, `:help delete()` (read 2026-11-23): "The symbolic link itself is deleted, not what it points to."
