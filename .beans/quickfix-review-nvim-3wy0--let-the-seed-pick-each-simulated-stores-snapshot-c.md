---
# quickfix-review-nvim-3wy0
title: Let the seed pick each simulated store's snapshot cache size, 0 included
status: todo
type: task
priority: normal
created_at: 2026-11-24T17:17:38Z
updated_at: 2026-11-28T21:20:38Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-sctl
    - quickfix-review-nvim-deq9
    - quickfix-review-nvim-djkn
---

## Review

**Decision: In the seeded crash tests, each simulated Neovim keeps 0, 1 or 8 recently read snapshots in memory, and every snapshot it loads is checked.**

- Loading snapshots while keeping none, one or the usual 8 in memory must give back what was saved.
- Tests only, plus a setting only the tests use: Neovim still keeps 8 snapshots in memory.
- Seeds may take different steps than today: the added loads change how the simulated Neovims interleave.

| Situation | What you'll see |
|---|---|
| A seeded run loads a snapshot whose lines differ from what was saved, at any count kept in memory | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps, how many snapshots each simulated Neovim keeps among them, then the load that failed. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** each store's own cache, quickfix-review-nvim-sctl; snapshots read and written on the simulated disk, quickfix-review-nvim-a5sn; snapshot puts and the shared snapshot check in the kill and power-cut runs, quickfix-review-nvim-deq9; the `power loss` run itself, quickfix-review-nvim-djkn.

**My choices, unconfirmed:** the sizes 0, 1 and 8; the option name `snapshot_cache_size`; the loads join `killed store` and `power loss` rather than a new property.

**Background**: the cache holds a fixed 8 entries [E1], and `state.new` keeps only the services it knows [E2], so a test cannot give a store another size. `S.new_store` makes every simulated store, its entropy from the rng it is given [E3].

## The edit

### Commit 1: A store option for the snapshot cache size

`state.new` takes `snapshot_cache_size`, a whole number of entries, 8 when absent, and the store's snapshot cache holds at most that many. 0 caches nothing: every `get` reads the file. The default store keeps 8; the doc comment on `M.new` lists the option.

### Commit 2: Share the acknowledged snapshots in sim_check

A behaviour-preserving move in `test/sim_check.lua`: deq9's walk over acknowledged adds becomes a function returning each one's sha and saved lines. deq9's byte check calls it; its result is unchanged.

### Commit 3: Seeded cache sizes in the crash runs

`S.new_store(rng, pid, cache_size)` passes `cache_size` to `state.new`, 8 when absent, so the fixed-rng callers keep today's store, and adds a step naming the store's pid and size. The `killed store` and `power loss` runs draw each store's size from 0, 1 and 8 with a generator of their own, built from the seed, never from the store's rng, whose bytes are its entropy. One get check in `sim_check.lua`, over Commit 2's function, gets each sha in a given store and compares with the saved lines; the runs call it for a live store at steps drawn from that same generator, and for a new store after the kill or cut.

## Verify

### Tests

`scripts/test.sh test/test_snapshots.lua test/test_sim_kill.lua test/test_sim_power.lua` → exit 0

`scripts/test.sh` → exit 0

- [ ] (commit 1) cache size 0: a store with size 0 gets a snapshot, its file is removed, its next get → nil; with size 1, getting a second sha evicts the first.
- [ ] (commit 3) Over the default seeds, stores of each size run, every get returns the saved lines, and one seed run twice → the same steps.

### Manual

- [ ] (commit 3) Make `get` return a cached entry for the wrong path when the cache has more than one entry, locally → a seeded run fails at size 8 and not at 0; restore it.

---

## Evidence

### Code

**E2.** `state.lua` `M.new` copies into the store only the service names `default_services` has, each from `services` or the default.

**E3.** `sim_fs.lua` `S.new_store(rng, pid)` makes every simulated store with `state.new`, its `random` service drawing from `rng`.

### Lists

**E1.** The snapshot cache holds 8 entries: `rg -c '^local CACHE_SIZE = 8$' lua/quickfix-review/snapshots.lua` → prints `1`
