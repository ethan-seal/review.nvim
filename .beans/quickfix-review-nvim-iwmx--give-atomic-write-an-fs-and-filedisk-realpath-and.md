---
# quickfix-review-nvim-iwmx
title: Give atomic_write an fs, and file.disk realpath and fchmod
status: todo
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-23T23:32:00Z
updated_at: 2026-11-23T23:43:45Z
parent: quickfix-review-nvim-r0oe
---

## Review

**Refactor: `storage.atomic_write` takes an fs, defaulting to `file.disk`; `file.disk` and the simulator gain `realpath` and `fchmod`.**

**For:** quickfix-review-nvim-a5sn, which passes a store's fs to `atomic_write`; quickfix-review-nvim-koc9, whose adopt needs `realpath`.

**Not in this bean:** snapshots through the store's fs, quickfix-review-nvim-a5sn; export's write of the user's file, which keeps `file.disk` (quickfix-review-nvim-r0oe).

**Background**: `storage.atomic_write` calls vim.uv itself: realpath, stat, open, fchmod, write, fsync, close, rename and unlink, then fsyncs directories through `segment.fsync_dir` on its default fs [E1][E5]. `file.disk` has no realpath or fchmod [E6]. `test/sim_fs.lua` implements `file.disk`'s names [E2]. `export.lua` writes the user's export file with `atomic_write` [E3].

## The edit

### Commit 1: Pin atomic_write's symlink and mode handling

Tests only, on disk, passing on today's code: see Verify.

### Commit 2: Give file.disk realpath and fchmod, and atomic_write an fs

`file.disk` gains `realpath(path)` and `fchmod(fd, mode)`, each returning what the vim.uv function of that name does and looking it up at each call, as the others do [E4]. `test/sim_fs.lua` gains twins with the same returns, each yielding to the scheduler first:

- `realpath`: the path without trailing slashes when it exists (the simulator has no symlinks), else fails `ENOENT`.
- `fchmod`: sets the permission bits of the handle's inode and stamps its ctime.

`storage.atomic_write(path, str, tmp_dir, fs)` makes every file operation through `fs`, default `file.disk`, its directory fsyncs included. It keeps its own write steps rather than `segment.create_file`'s: those open exclusively, ignore close's result and set no exact mode, and changing them would change how segments are created.

## Verify

### Tests

```sh
scripts/test.sh test/test_snapshots.lua test/test_sim_writer.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) In `test/test_snapshots.lua`, on disk: `atomic_write` over a symlink to a file → the link is still a link and its target holds the new bytes; over an existing file of mode 0666, under a umask of 022 set through FFI for the test → still 0666.
- [ ] (commit 2) In `test/test_sim_writer.lua`, as a simulated store, its folder made: `atomic_write` through the simulator's fs of a new file → mode 0644 and the bytes; over an existing file holding other bytes → the new bytes; `fchmod` of an open file to 0600 → its stat shows 0600; `realpath` of a missing path → nil and an `ENOENT` error; `/sim` still does not exist on disk.

### Manual

- [ ] (commit 2) Drop the `fchmod` call from `atomic_write` locally → the 0666 check fails; restore it.

### Code review

- `rg -n "uv\.fs_" lua/quickfix-review/storage.lua` prints nothing.
- The existing snapshot and export tests are not edited.

## Do not

- Do not default `atomic_write`'s fs to `state.fs()`: export would write the user's file through a store's fs.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/storage.lua` `atomic_write`, in order: realpath of `path` (or `path`), stat of it, open of a temp with `w` and the existing file's mode, fchmod of that mode when the file exists, write, fsync, close, rename over the target, `segment.fsync_dir` of the target's folder and, when given, of `tmp_dir`. A failure after the open unlinks the temp, closing it first while it is open.

**E2.** `test/sim_fs.lua` `fs` holds one function per `file.disk` name, each taking and returning what `file.disk`'s does.

**E3.** `lua/quickfix-review/export.lua` calls `storage.atomic_write(filename, content)` for the export file.

**E4.** `lua/quickfix-review/file.lua` `M.disk`: each function backed by vim.uv calls `uv.fs_*` inside its body, so a swapped `vim.uv` field is used.

### Lists

**E5.** `lua/quickfix-review/storage.lua` has ten lines calling `uv.fs_`.
```sh
grep -c "uv\.fs_" lua/quickfix-review/storage.lua
```
→ prints `10`

**E6.** `lua/quickfix-review/file.lua` names neither realpath nor fchmod.
```sh
grep -cE "realpath|fchmod" lua/quickfix-review/file.lua
```
→ prints `0`
