---
# quickfix-review-nvim-14e9
title: Read :ReviewHistory's journal through the store's fs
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

**Refactor: `history_view` lists, reads and stats the review's journal through `state.fs()`; `log.read` takes an fs.**

**For:** quickfix-review-nvim-koc9, whose adopt reads segments with `log.read` and needs to pass its fs; and the smell of a view reading a review's files past its store's fs.

**Not in this bean:** the review location the view resolves, which stays `location.resolve()`, not planned.

**Background**: `history_view.history_rows` syncs the journal unless it is already this location's, lists segments with `segment.list(loc.events)` and reads them newest first with `log.read`, stopping at 50 events without a comment id; neither call is given an fs. `history` stats `store.events_dir()` with `uv.fs_stat` [E1]. The sync already reads through the store's fs [E2]. `log.read` takes no fs and reads with `file.read` on its default, `file.disk`; `file.read` takes an fs [E3]. `log.read` has two callers, the view and adopt [E4]. No test runs `:ReviewHistory` on a review without segments [E5].

## The edit

### Commit 1: Pin :ReviewHistory on a review without segments

Tests only, passing on today's code: see Verify.

### Commit 2: Read the history through the store's fs

- `log.read(path, from, lines, seen, fs)` hands `fs` to `file.read`, defaulting to `file.disk` like every fs argument in the store; its callers pass the store's. Its other results stay the same.
- `history_rows` and `history` take `state.fs()` and pass it to `segment.list`, `log.read` and the stat of the events folder. Messages stay the same.

## Verify

### Tests

```sh
scripts/test.sh test/test_storage_dir.lua test/test_sealing.lua test/test_log.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) In `test/test_storage_dir.lua`, `history()` with no events folder → prints `No review history yet`; with an empty events folder → prints `no segments in <events folder>`.
- [ ] (commit 2) A store made with `state.new`, its review service `location.resolve` and its fs one that records each call and forwards it to `file.disk`, syncs a review of two segments holding fewer than 50 events, then the record is cleared → `history_rows()` lists the folder and reads both segments through that fs; `history()` on a review without segments stats the events folder through it.

### Manual

- [ ] (commit 2) Drop the fs from the `log.read` call in `history_rows` locally → the recording test fails; restore it.

### Code review

- `rg -n "uv\.fs_" lua/quickfix-review/history_view.lua` prints nothing.
- The existing history tests pass unchanged.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/history_view.lua` `history_rows`, in order:
1. calls `sync.sync()` when `journal.key()` is not `loc.events`;
2. lists segments with `segment.list(loc.events)`;
3. reads them newest first with `log.read(path, 0, 0, seen)`, stopping without a comment id once it has 50 events, and at the first older segment it can't read.

`history` calls `uv.fs_stat(store.events_dir())` when `history_rows` fails, printing the error when the folder exists and `No review history yet` when it does not.

**E2.** `lua/quickfix-review/store/migrate.lua` `open` lists the events folder and loads the journal with `state.fs()`.

**E3.** `lua/quickfix-review/log.lua` `read(path, from, lines, seen)` calls `file.read(path, from)`; `lua/quickfix-review/file.lua` `read(path, from, upto, fs)` reads through `fs`, default `M.disk`.

### Lists

**E4.** `log.read` is called in `lua/quickfix-review/history_view.lua` and `lua/quickfix-review/store/adopt.lua` only.
```sh
rg -l "log\.read\(" lua | sort
```
```expect
lua/quickfix-review/history_view.lua
lua/quickfix-review/store/adopt.lua
```

**E5.** No test in `test/` checks `no segments in` or `No review history yet`.
```sh
rg -c "no segments in|No review history yet" test
```
→ exit 1
