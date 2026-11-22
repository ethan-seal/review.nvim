---
# quickfix-review-nvim-4g2z
title: Give each plugin store its own process state
status: completed
type: feature
priority: normal
created_at: 2026-11-19T21:09:01Z
updated_at: 2026-11-22T15:53:50Z
parent: quickfix-review-nvim-lmmg
---

## Review

**Decision: Let one test act like two Neovims open on the same review, without starting two Neovims.**

- An internal rework (a behaviour-preserving refactor): you see no change.
- The plugin you run still finds your review from your current directory, follows a `:cd`, and updates your comment list as today.
- Nothing else changes; files are read and written as today.

| Situation | What you'll see |
|---|---|
| You add or save comments, pick up comments another Neovim added (or `:ReviewLoad`), in one Neovim or two | The same comments and messages, and the same wait while another Neovim saves, as today. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** routing file operations, the lock's own files included, through a stand-in filesystem, quickfix-review-nvim-y8pj; a simulated flock, quickfix-review-nvim-y4uh; two stores saving at once in the simulator, quickfix-review-nvim-y4uh.

**My choices, unconfirmed:** none.

**Background.** `lua/quickfix-review/store/journal.lua` keeps replayed state in module locals [E1], and more module state lives in sync, journal, location, view and lock [E5]. `lua/quickfix-review/store/sync.lua` `mutate_at` coordinates writes under the lock [E2]. `lua/quickfix-review/log.lua` `event` stamps IDs from a module nonce and counter, and the module takes its clock and entropy from `vim.uv` [E3]. `lua/quickfix-review/store/lock.lua` tracks held locks per Lua state, waits by sleeping, and judges a holder by its pid [E4]; temp names come from the pid [E6].

## The edit

### Commit 1: Gather the plugin's process state into one default store

The default store is one table holding the state of [E1] and [E5] and `log`'s `nonce` and `counter` [E3]; the modules keep it there instead of in their own locals. Call sites, `location.resolve()` and all behaviour stay the same. Quickfix-window state (`qf_id`, `view_scheduled`, `views`, the view hooks), `notify`'s once-only record, `lock.backend`, the sync debounce setting, `location`'s `RETRY_NS`, `snapshots`' `warned`, `history_view`'s `history_seen`, and the path and git caches of `utils` and `snapshots` stay module-level.

### Commit 2: Read the review, clock, wait, entropy and process identity through the default store

The store's process services are its review, clock, wait, entropy and process identity. Today's sources become the default store's services, so behaviour is unchanged.

- Each `location.resolve()` call reached from a store operation (the files of [E8]) reads the store's review. The default store's review is `location.resolve()`, so the pin during a change and the `:cd` check work as today [E2]. `history_view` shows the default store and keeps `location.resolve()`.
- The store's clock serves every clock read in the files of [E7]; `utils`'s git timeouts, `context`'s capture timeout and `edit`'s `created_at` stay on the real clock.
- Both locks wait through the store's wait; the default sleeps [E4].
- Nonce, comment IDs, journal ids and break-aside names come from the store's entropy [E3][E4].
- Process identity is a pid and a liveness check of other pids. Temp names, staging names, the mkdir lock's pid and its stale check use it [E4][E6].
- `lock.with_lock` takes an optional store, default the default store; `journal.locked` still calls it through the module table, and `adopt`'s nested call keeps the default [E4].

### Commit 3: Give each plugin store its own process state

Any number of stores can be made from a review and services; each owns its own copy of commit 1's state, its sync (debounce and read-only sync included) and its comment list, and can add and sync through `mutate_at`, and flush. The quickfix window shows the default store's list; only the default store's `mutate_at` renders it.

- Each store counts events from 0; event IDs differ across stores because their nonces do [E3].
- Every store runs the production lock with its own `held` and `flock_unsupported`. A nested call skips the lock only in the store that holds it. Two stores exclude each other through the lock files: each opens its own flock file description [E4][E9], and on the mkdir lock alone each needs its own pid, so stores in one process are given different pids [E4].

## Verify

### Tests

```sh
scripts/test.sh test/test_sync.lua test/test_lock.lua test/test_sealing.lua test/test_storage_dir.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) The existing suite, unchanged → still passes.
- [ ] (commit 2) The default store, adding before and after a `:cd` into another repository → each add lands in the review of the directory it was made in.
- [ ] (commit 2) The existing suite, unchanged → still passes.
- [ ] (commit 3) Two stores alternating completed adds and syncs over a seeded schedule → each advances its own position only when it runs, their event IDs differ, and both list what the default store lists for the same operations.
- [ ] (commit 3) Store B takes a review's lock while store A holds it, on disk in one process → B returns `Timed out waiting for the lock <flock path>` without running its function; a nested call in A runs at once.
- [ ] (commit 3) The existing suite, `test/test_lock.lua`'s child-process tests included, unchanged → still passes.

### Manual

- [ ] Temporarily give both stores the same entropy. The two-store test fails on duplicate event IDs. Restore it.
- [ ] Temporarily share one `held` across stores. The B-while-A test fails: B runs at once. Restore it.

### Code review

- `lock.lua`'s flock, mkdir lock, deadline and stale logic are unchanged; position, replayed state, event counter, nonce, `held` and `flock_unsupported` are per store.

## Do not

- Do not keep `held` module-level for non-default stores: a store would run its function at once while another store holds the lock, and two writers append together with no error [E4].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/journal.lua` keeps `reduced` and `synced` (holding the reader) in module locals.

**E2.** `lua/quickfix-review/store/sync.lua` `sync_data` reads the review `location.resolve()` returns; `mutate_at` syncs, appends and syncs again under the lock. `lua/quickfix-review/store/location.lua` `resolve` returns the location `with_location` pins around every `lua/quickfix-review/store.lua` change; else a fresh one from a set `storage_file`, or its cache until the cwd, storage option or retry window changes.

**E3.** `lua/quickfix-review/log.lua` `event` IDs are `nonce .. '-' .. counter` (module locals), its `ts` from `uv.gettimeofday`; `nonce` is `uv.random(4)` at load, `new_journal_id` `uv.random(8)`. `lua/quickfix-review/store/record.lua` `new_id` draws comment IDs from `uv.random(8)`.

**E4.** `lua/quickfix-review/store/lock.lua`:
1. `with_lock` runs `fn` at once when the lock or flock path is in module-level `held`; else flock then mkdir lock, or mkdir alone when `backend` isn't flock, the path is in `flock_unsupported`, or flock fails not by contention.
2. `with_flock` opens the flock file with `uv.fs_open`, retries `flock(LOCK_EX|LOCK_NB)`, and closes it after `fn`.
3. `take` makes the mkdir lock with `uv.fs_mkdir`; `stale`, `release` and `take` compare its pid with `uv.os_getpid()` (own pid: stale); `stale` asks `log.pid_alive` (`uv.kill`).
4. `break_lock` names its aside from the pid and `uv.random(4)`.
5. Both locks wait with `uv.sleep` against a `uv.hrtime` deadline.

`lua/quickfix-review/store/journal.lua` `locked` calls `lock.with_lock` through the module table.

**E5.** Other module state: `lua/quickfix-review/store/journal.lua` `seen`, `bad_notified`; `lua/quickfix-review/store/sync.lua` `generation`, `last_debounced`; `lua/quickfix-review/store/location.lua` `resolved`, `good_roots`, `pinned`; `lua/quickfix-review/store/view.lua` `comments`, `by_path`, `by_id`, `unresolved`; `lua/quickfix-review/store/lock.lua` `held`, `flock_unsupported`.

### Lists

**E6.** `uv.os_getpid()` names temp, staging and lock files at exactly these counts.
```sh
grep -c 'os_getpid' lua/quickfix-review/store/segment.lua lua/quickfix-review/store/location.lua lua/quickfix-review/store/lock.lua lua/quickfix-review/store/adopt.lua
```
```expect
lua/quickfix-review/store/segment.lua:5
lua/quickfix-review/store/location.lua:1
lua/quickfix-review/store/lock.lua:4
lua/quickfix-review/store/adopt.lua:2
```

**E7.** `lua/quickfix-review/log.lua`, `lua/quickfix-review/store/record.lua`, `lua/quickfix-review/store/sync.lua`, `lua/quickfix-review/store/location.lua`, `lua/quickfix-review/store/lock.lua` and `lua/quickfix-review/store/maintenance.lua` read a clock on exactly these many lines.
```sh
cd lua/quickfix-review && grep -cE 'hrtime|gettimeofday|os\.time\(' log.lua \
  store/record.lua store/sync.lua store/location.lua store/lock.lua store/maintenance.lua
```
```expect
log.lua:1
store/record.lua:1
store/sync.lua:2
store/location.lua:3
store/lock.lua:6
store/maintenance.lua:1
```

**E8.** `lua/quickfix-review/store.lua`, `lua/quickfix-review/snapshots.lua`, `lua/quickfix-review/store/sync.lua`, `lua/quickfix-review/store/adopt.lua` and `lua/quickfix-review/store/maintenance.lua` name `location.resolve()` on exactly these many lines.
```sh
cd lua/quickfix-review && grep -c 'location\.resolve()' store.lua snapshots.lua \
  store/sync.lua store/adopt.lua store/maintenance.lua
```
```expect
store.lua:11
snapshots.lua:2
store/sync.lua:2
store/adopt.lua:1
store/maintenance.lua:1
```

### Outside

**E9.** flock(2): locks belong to open file descriptions; `LOCK_EX` through one blocks `LOCK_EX` through another `open`'s, even in one process; closing every fd of a description releases it. man-pages 6.20, checked 2026-11-19.
