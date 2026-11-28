---
# quickfix-review-nvim-r0oe
title: Reach a review's files only through the store's fs
status: todo
type: epic
priority: normal
created_at: 2026-11-22T21:34:30Z
updated_at: 2026-11-28T21:14:41Z
---

## Review

**Decision: A review's own files go through one route to disk, which tests can replace with a simulated disk that crashes or loses power.**

- The journal and the lock already go through it. Snapshot writes, the startup cleanup of leftover temp files and `qfr.lua adopt` still write to disk on their own.
- Switched over one part at a time; you see no change in use: files are written exactly as now.
- What it buys: the tests that simulate a killed Neovim or a power cut can then kill, freeze or cut the power during snapshot writes, the startup temp-file cleanup and adopt, as they already do for the journal.

**Breaks or can't be undone:** nothing.

**Not in this epic:** the files you comment on, which are not review storage, not planned; the file you export to, which is written as now.

**My choices, unconfirmed:** one task per part (snapshots, temp cleanup, adopt, :ReviewHistory), plus one for the all-or-nothing file write that snapshots and your export file share (a reader sees the old file or the new one, never half of it), each changing only how that part reaches disk.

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
| quickfix-review-nvim-iwmx `atomic_write` takes an fs; `file.disk` gains `realpath`, `fchmod` | snapshot and export writes | yes |
| quickfix-review-nvim-y13m The temp sweep through the store's fs (adds `lstat`, `rmtree`) | the startup sweep only | yes |
| quickfix-review-nvim-14e9 `:ReviewHistory`'s listing, reads and stat through the store's fs (`log.read` takes an fs) | the history view | yes |
| quickfix-review-nvim-sctl The snapshot cache kept in the store, not the module | snapshot reads; tests | yes |
| quickfix-review-nvim-b14i Adopt copies each snapshot through a temp (bug) | `qfr.lua adopt` outside Git only | yes (quickfix-review-nvim-gbg3 is completed) |
| quickfix-review-nvim-a5sn Snapshots through the store's fs | every comment add, save and re-anchor | after quickfix-review-nvim-7crw, quickfix-review-nvim-iwmx and quickfix-review-nvim-sctl |
| quickfix-review-nvim-koc9 `qfr.lua adopt` through the store's fs (adds `entries`) | `qfr.lua adopt` only | after quickfix-review-nvim-rl68, quickfix-review-nvim-fm32, quickfix-review-nvim-iwmx, quickfix-review-nvim-y13m and quickfix-review-nvim-14e9 |
| quickfix-review-nvim-d6a6 A snapshot another Neovim has not yet flushed can be taken as saved (bug) | every comment add | after quickfix-review-nvim-a5sn and quickfix-review-nvim-djkn |
| quickfix-review-nvim-deq9 Simulated kills and power cuts during snapshot writes and adopt | tests only | after quickfix-review-nvim-a5sn, quickfix-review-nvim-koc9, quickfix-review-nvim-djkn, quickfix-review-nvim-sctl, quickfix-review-nvim-b14i, and the findings quickfix-review-nvim-gbg3 and quickfix-review-nvim-d6a6 |
| quickfix-review-nvim-3wy0 (draft) The seed picks each simulated store's snapshot cache size, 0 included | tests only | after quickfix-review-nvim-sctl, quickfix-review-nvim-deq9 and quickfix-review-nvim-djkn |

## Shared hazards

- Each new `file.disk` call looks its `vim.uv` function up when called, as the existing ones do, so tests that swap a `vim.uv` field keep working.
- Each new call gets a simulated twin in `test/sim_fs.lua` with the same returns, in the same commit.
- A function that takes an fs defaults it to `file.disk`, never to `state.fs()` inside a module `file.lua` must not require (`log.lua` rule in `file.lua`'s header).

## Acceptance for the whole arc

- `rg -n "uv\.fs_|io\.open|os\.remove|os\.rename|vim\.fn\.(mkdir|delete|isdirectory)" lua/quickfix-review/storage.lua lua/quickfix-review/snapshots.lua lua/quickfix-review/history_view.lua lua/quickfix-review/store -g '!record.lua' -g '!view.lua'` prints nothing (those two resolve the user's source paths).
- `scripts/test.sh` → exit 0.
