---
# quickfix-review-nvim-sctl
title: Keep the snapshot cache in the store
status: todo
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-24T17:17:19Z
updated_at: 2026-11-28T02:00:34Z
parent: quickfix-review-nvim-r0oe
---

## Review

**Refactor: each store keeps its own snapshot cache and corrupt-snapshot warnings, in a store slot.**

**For:** quickfix-review-nvim-a5sn and quickfix-review-nvim-deq9. Their simulated stores share one snapshot path [E3], so once a5sn reads snapshots through the store's fs, a `get` in one test or after a kill could be answered from another store's memory. A store started after a kill or a power cut then starts with an empty cache, as a restarted Neovim does.

**Not in this bean:** the seed choosing each simulated store's cache size, quickfix-review-nvim-3wy0.

**Background**: `snapshots.lua` keeps the snapshots it read and the paths it warned about in module locals keyed by path [E1], so every store of the process shares them. `state.slot` already gives a module its own state in each store [E2], and only tests make a second store [E4].

## The edit

### Commit 1: Keep the snapshot cache in the store

The snapshot cache and the warned set become per-store state: a `state.slot` of `snapshots.lua`, so each store has its own and a new store starts with both empty [E2]. The slot keeps the table its init returned for the store's life, so `_clear_cache` empties the current store's cache and warned set in place rather than replacing them. The cache's size, eviction order and keys, and the warning's text, stay as they are. The new tests call `get` inside each store's `run`, since `get` works on the current store.

## Verify

### Tests

The existing snapshot tests pass unedited: `scripts/test.sh test/test_snapshots.lua test/test_relocate.lua` → exit 0

The whole suite: `scripts/test.sh` → exit 0

New tests in `test_snapshots.lua`, on two stores from `state.new` on one review:

- [ ] (commit 1) one cache per store: A gets a snapshot, its file is removed, then B's get of that sha → nil, A's → the lines.
- [ ] (commit 1) warnings per store: a corrupt snapshot got twice in A warns once; got in B, it warns once more.

### Manual

- [ ] (commit 1) Make the slot's init return one table shared by every store, locally → the one-cache-per-store test fails; restore it.

---

## Evidence

### Code

**E2.** `state.lua` `M.slot(name, init)` gives each store its own state for a module, made by `init` on first use.

**E3.** `sim_fs.lua` `M.LOC` is one fixed location whose snapshots folder is `/sim/review.json.snapshots`, and `S.new_store` puts every simulated store on it.

### Lists

**E1.** `snapshots.lua` keeps its cache and warned set in module locals: `rg -c '^local (cache|warned) = ' lua/quickfix-review/snapshots.lua` → prints `2`, after exit 1

**E4.** No code under `lua/` makes a store with `state.new`: `rg -l 'state\.new\(' lua` → exit 1
