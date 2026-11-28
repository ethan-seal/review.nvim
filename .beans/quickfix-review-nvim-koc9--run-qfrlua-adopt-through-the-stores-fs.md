---
# quickfix-review-nvim-koc9
title: Run qfr.lua adopt through the store's fs
status: todo
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-23T23:10:27Z
updated_at: 2026-11-28T03:50:29Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-rl68
    - quickfix-review-nvim-fm32
    - quickfix-review-nvim-y13m
    - quickfix-review-nvim-14e9
    - quickfix-review-nvim-iwmx
---

## Review

**Refactor: `store/adopt.lua` reaches both reviews' files only through `state.fs()`, and takes the old review's lock as the current store.**

**For:** quickfix-review-nvim-deq9, whose simulated kills and power cuts need an adopt run by a simulated store to read and write only that store's simulated fs.

**Not in this bean:** which snapshots adopt copies, quickfix-review-nvim-rl68; its refusal of comments on Git-ignored files, quickfix-review-nvim-fm32, whose git calls read the user's tree and stay on disk; `realpath` from quickfix-review-nvim-iwmx; `lstat` and `rmtree` from quickfix-review-nvim-y13m; `log.read`'s fs from quickfix-review-nvim-14e9.

**Background**: `store/adopt.lua` calls vim.uv, `os.remove` and `vim.fn` file functions itself, and lists the old snapshots with `uv.fs_scandir`, copying only entries of kind `file` [E5][E6]. It calls store helpers that take an fs, defaulting to `file.disk`, without one, and `log.read`, which takes none [E1][E4]. It takes the old review's lock without a store, so as the default store [E2]. A store's fs is `state.fs()` [E3]. No test fails an adopt after the copy [E7].

## The edit

### Commit 1: Pin adopt's undo when the journal can't be moved in

Tests only, on disk, passing on today's code: see Verify.

### Commit 2: Adopt through the store's fs

`file.disk` gains `entries(dir)`: the names in `dir` with their kinds, as a list of `{ name, type }` with `type` as `uv.fs_scandir_next` gives it (nil when the filesystem doesn't say), or nil, an error and its name. Its twin in `test/sim_fs.lua` gives `file` or `directory`, yielding first.

`M.adopt` takes `state.fs()` once and passes it to adopt.lua's helpers and to every store helper it calls that takes an fs, `log.read` included; `lock.with_lock` on the old review also gets `state.current()`, as `journal.locked` passes it [E2]. Each direct call becomes:

| Today | Through `fs` |
|---|---|
| `uv.fs_<name>` | `fs.<name>` |
| `uv.fs_scandir` and `uv.fs_scandir_next` | `fs.entries` |
| `os.remove` | `fs.unlink` |
| `vim.fn.isdirectory` | `segment.is_dir(path, fs)` |
| `vim.fn.mkdir(path, 'p')` | `segment.ensure_dir(path, fs)` |
| `vim.fn.delete(path, 'rf')` | `fs.rmtree` |

- `copy_file` and the snapshot copy keep their own write steps rather than `segment.create_file`, which fsyncs per file and words an open failure as a write failure.
- Messages and results stay the same.

## Verify

### Tests

```sh
scripts/test.sh test/test_storage_dir.lua test/test_cli.lua test/test_sim_adopt.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) In `test/test_storage_dir.lua`, on disk: adopt into an in-repo review holding `events/.gitattributes` and an empty journal, `vim.uv.fs_rename` failing only onto `events/` → false with `Could not move <staging> to <events>: <error>`; the marker and `events/` restored byte for byte; no `events.adopt-*` or `events.replaced-*` left.
- [ ] (commit 2) In a new `test/test_sim_adopt.lua`, run from `test/run.lua`: a simulated store whose review is a flat `location.stdpath_location` under `/sim`, `per_project` and `root` set, adopts an old flat review planted in the simulator, two segments and a snapshot its comment names → true; the adopted segments and snapshot are in the simulator under the new review; `/sim` still does not exist on disk. Flat, as fm32's check runs only in the repo.
- [ ] (commit 2) `entries` on disk of a folder with a file, a folder and a symlink → the kinds `uv.fs_scandir_next` gives; in the simulator → `file` and `directory`.

### Manual

- [ ] (commit 2) Pass `file.disk` instead of `state.fs()` at the top of `M.adopt` locally → the simulated adopt test fails; restore it.

### Code review

- `rg -n "uv\.fs_|os\.remove|vim\.fn\.(mkdir|delete|isdirectory)" lua/quickfix-review/store/adopt.lua` prints nothing.
- Every call in adopt.lua to a helper that takes an fs passes it.
- The existing adopt tests in `test/test_storage_dir.lua` and `test/test_cli.lua` pass unchanged.

## Do not

- Do not judge a snapshot's kind with `lstat` or `stat` in place of the listing's: where the filesystem gives no kind, today's skip would turn into a copy, and `stat` would copy a link's target.
- Do not replace an `lstat` with `stat`: a symlinked marker would be followed.
- Do not leave `lock.with_lock` without `state.current()`: a simulated adopt would take the old review's lock with the default store's pid and held locks.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` calls without an fs:
1. `has_review(loc)` and `journal.inspect(old.events)` in `refusal`;
2. `journal.replay(loc.events)`, `segment.list` and `log.read` in `empty_journal`;
3. `location.read_bytes(src)` in `copy_file`;
4. `segment.fsync_dir(to)` and `segment.fsync_dir(tmp_dir)` in `copy_snapshots`;
5. in `M.adopt`: `location.ensure_tmp`, `journal.locked(loc, fn)`, `lock.with_lock(old, fn)`, `journal.replay(old.events)`, `log.append(last, events, lmode)`, `segment.create_file(staged_marker, ..., tmp)` and `segment.fsync_dir`.

**E2.** `lua/quickfix-review/store/lock.lua` `with_lock(loc, fn, store, fs)` defaults `store` to the default store and `fs` to `file.disk`; `lua/quickfix-review/store/journal.lua` `locked(loc, fn, fs)` calls it with `state.current()` and `fs`.

**E3.** `lua/quickfix-review/store/state.lua` `M.fs()` returns the current store's `fs` service, `file.disk` for the default store.

**E4.** Each takes a trailing `fs` defaulting to `file.disk`: `segment.list`, `segment.fsync_dir`, `segment.create_file` and `segment.ensure_dir` in `lua/quickfix-review/store/segment.lua`; `log.append` in `lua/quickfix-review/log.lua`, whose `read(path, from, lines, seen)` takes none; `journal.inspect`, `journal.replay` and `journal.locked` in `lua/quickfix-review/store/journal.lua`; `has_review`, `ensure_tmp` and `read_bytes` in `lua/quickfix-review/store/location.lua`.

### Lists

**E5.** `lua/quickfix-review/store/adopt.lua` has at least ten lines calling vim.uv, `os.remove` or `vim.fn` file functions.
```sh
rg -n "uv\.fs_|os\.remove|vim\.fn\.(mkdir|delete|isdirectory)" lua/quickfix-review/store/adopt.lua
```
→ 10+ lines

**E6.** `lua/quickfix-review/store/adopt.lua` copies a snapshot only of listing kind `file`.
```sh
grep -c "kind == 'file'" lua/quickfix-review/store/adopt.lua
```
→ prints `1`

**E7.** `test/test_storage_dir.lua` has no test failing adopt's move of the journal into place.
```sh
grep -c "Could not move" test/test_storage_dir.lua
```
→ prints `0`
