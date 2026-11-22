---
# quickfix-review-nvim-r0oe
title: Reach a review's files only through the store's fs
status: todo
type: epic
priority: normal
created_at: 2026-11-22T21:34:30Z
updated_at: 2026-11-22T21:34:34Z
---

## Review

**Decision: Every read and write of a review's own files goes through one replaceable filesystem layer, moved over one module at a time.**

- An injected filesystem interface: the journal and the lock already use one (`state.fs()`, default `file.disk`); snapshots, the temp sweep and `qfr.lua adopt` still call `vim.uv`, `io` and `vim.fn` directly.
- You see no change in use: `file.disk` wraps `vim.uv` one to one.
- What it buys: the simulator can then kill, freeze or cut the power during snapshot writes, the temp sweep and adopt, as it already does for the journal.

**Breaks or can't be undone:** nothing.

**Not in this epic:** the user's own source files (`track.lua`, `utils.lua`, `context.lua`, `record.lua` and `store/view.lua` reading or resolving them), which are not review storage, not planned; `export.lua`'s file, which the user picks: it stays on `file.disk` by default.

**My choices, unconfirmed:** one bean per module, each adding to `file.disk` and to `test/sim_fs.lua` only the calls it needs.

## Background

`lua/quickfix-review/file.lua` `M.disk` holds the fs calls the journal and lock make (`stat`, `open`, `fstat`, `read`, `close`, `write`, `fsync`, `link`, `unlink`, `mkdir`, `rmdir`, `rename`, `mkdirp`, `list`, `flock`), and `test/sim_fs.lua` implements the same names. A store's fs is its `fs` service (`store/state.lua`).

Direct calls left on review storage, by module:

| Module | Direct calls | Calls `file.disk` lacks |
|---|---|---|
| `storage.lua` `atomic_write` (snapshots, export) | `fs_realpath`, `fs_stat`, `fs_open`, `fs_fchmod`, `fs_write`, `fs_fsync`, `fs_close`, `fs_rename`, `fs_unlink` | `realpath`, `fchmod` |
| `snapshots.lua` `put`, `get` | `fs_stat`, `io.open` reads, `vim.fn.isdirectory`/`mkdir` | none beyond `atomic_write`'s |
| `store/maintenance.lua` `sweep_tmp` | `fs_scandir`, `fs_stat`, `fs_lstat`, `os.remove`, `vim.fn.delete` | `lstat`, a listing with entry types, a recursive remove |
| `store/adopt.lua` | `fs_open`/`write`/`fsync`/`close`, `fs_link`, `fs_rename`, `fs_rmdir`, `fs_lstat`, `fs_realpath`, `fs_scandir`, `os.remove`, `vim.fn.mkdir`/`delete`/`isdirectory` | `lstat`, `realpath`, a listing with entry types, a recursive remove |
| `history_view.lua` | one `fs_stat` of the events dir | none |

## Subtasks, in order

| Bean | Blast radius | Workable now |
|---|---|---|
| Snapshots through the store's fs (`storage.atomic_write` takes an fs; `snapshots.put`/`get` use `state.fs()`) | every comment add, save and re-anchor | after quickfix-review-nvim-7crw, which changes `snapshots.put`'s mkdir |
| The temp sweep through the store's fs | the startup sweep only | yes |
| `qfr.lua adopt` through the store's fs | `qfr.lua adopt` only | after quickfix-review-nvim-rl68 and quickfix-review-nvim-fm32, which rewrite parts of `adopt.lua` |
| `history_view.lua`'s stat through the store's fs | the history view | yes |
| Simulated kills and power cuts during snapshot writes and adopt | tests only | after the snapshot and adopt beans, quickfix-review-nvim-jd7b's kill and quickfix-review-nvim-djkn's power cut |

## Shared hazards

- Each new `file.disk` call looks its `vim.uv` function up when called, as the existing ones do, so tests that swap a `vim.uv` field keep working.
- Each new call gets a simulated twin in `test/sim_fs.lua` with the same returns, in the same commit.
- A function that takes an fs defaults it to `file.disk`, never to `state.fs()` inside a module `file.lua` must not require (`log.lua` rule in `file.lua`'s header).

## Acceptance for the whole arc

- `rg -n "uv\.fs_|io\.open|os\.remove|os\.rename|vim\.fn\.(mkdir|delete|isdirectory)" lua/quickfix-review/storage.lua lua/quickfix-review/snapshots.lua lua/quickfix-review/history_view.lua lua/quickfix-review/store -g '!record.lua' -g '!view.lua'` prints nothing (those two resolve the user's source paths).
- `scripts/test.sh` → exit 0.
