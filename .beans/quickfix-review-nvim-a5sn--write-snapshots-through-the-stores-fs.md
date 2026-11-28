---
# quickfix-review-nvim-a5sn
title: Write snapshots through the store's fs
status: todo
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-23T23:10:27Z
updated_at: 2026-11-26T21:14:16Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-7crw
    - quickfix-review-nvim-iwmx
    - quickfix-review-nvim-sctl
---

## Review

**Refactor: `snapshots.put` and `get` do all their file work through the current store's fs.**

**For:** quickfix-review-nvim-deq9, whose kill and power-cut tests need a simulated store's snapshots to land on its simulated fs.

**Not in this bean:** `storage.atomic_write(path, str, tmp_dir, fs)` and the mode it keeps through an fs, quickfix-review-nvim-iwmx; the snapshots folder made through `segment.ensure_dir`, quickfix-review-nvim-7crw; each store's own snapshot cache, so one simulator's reads never answer another's, quickfix-review-nvim-sctl.

**Background**: `snapshots.lua` reaches its files through `vim.uv` and `io.open` itself [E3], so a store on the simulator's fs still puts and gets its snapshots on the real disk. The `location` and `segment` helpers the edit uses already take an fs, and `state.fs()` is the current store's [E1].

## The edit

### Commit 1: Reach snapshots through the store's fs

`snapshots.put` and `get` take `state.fs()` once per call and do every file operation through it.

| Call | Today | After |
|---|---|---|
| put | `uv.fs_stat(path)` | `fs.stat(path)` |
| put, get | local `read_file(path)` | `location.read_bytes(path, fs)` |
| put | `segment.ensure_dir(dir)` (from 7crw) | `segment.ensure_dir(dir, fs)` |
| put | `location.ensure_tmp(loc)` | `location.ensure_tmp(loc, fs)` |
| put | `storage.atomic_write(path, content, tmp_dir)` | same, plus `fs` (parameter from iwmx) |

**Removed:** `read_file` and the `uv` local, both unused after this.

**Unchanged:** signatures, results, error messages, snapshot paths, the cache.

## Verify

### Tests

`test_snapshots.lua` and `test_storage_dir.lua` pass unedited, with the new tests: `scripts/test.sh test/test_snapshots.lua test/test_storage_dir.lua test/test_sim_writer.lua` → exit 0

The whole suite: `scripts/test.sh` → exit 0

New tests in `test_sim_writer.lua`, each on a fresh simulator and a store from `S.new_store` unless it says otherwise:

- [ ] (commit 1) simulated put and get: put lines → the snapshot is in the simulator under `sim_fs.LOC.snapshots`, `/sim` does not exist on disk, and `get` of its sha gives the lines back.
- [ ] (commit 1) simulated snapshot already right: the snapshot file holds the right bytes → `put` returns its sha and the file keeps its inode and ctime.
- [ ] (commit 1) simulated snapshot wrong: the file holds wrong bytes of the right size, mode 0600 → `put` rewrites it with the right bytes, still 0600.
- [ ] (commit 1) simulated repo review: a store from `state.new` on `S.fs`, its review `location.repo_location('/sim/repo/.quickfix-review')` → `put` seeds `local/.gitignore` and writes the snapshot in the simulator, leaving no temp in `local/tmp`. Only this case reaches `ensure_tmp`'s work: `sim_fs.LOC` is not in a repo [E2][E4].

### Manual

- [ ] (commit 1) Pass `file.disk` instead of `state.fs()` in `snapshots.put` locally → the simulated put and get test fails; restore it.

---

## Evidence

### Code

**E1.** `location.lua` `read_bytes(path, fs)` and `ensure_tmp(loc, fs)`, and `segment.lua` `ensure_dir(dir, fs)`, reach their files through `fs`; `state.lua` `M.fs()` returns the current store's `fs` service.

**E2.** `location.lua` `ensure_tmp` returns nil, touching nothing, for a location without `in_repo`.

### Lists

**E3.** Once 7crw has landed, `snapshots.lua` calls `vim.uv` or `io.open` on three lines (the `uv` local, `uv.fs_stat`, `io.open`): `grep -cE 'vim\.(uv|loop)|uv\.fs_|io\.open' lua/quickfix-review/snapshots.lua` → prints `3`, after prints `0`

**E4.** `sim_fs.lua` never sets `in_repo`, so its `LOC` is not in a repo: `grep -c in_repo test/sim_fs.lua` → prints `0`
