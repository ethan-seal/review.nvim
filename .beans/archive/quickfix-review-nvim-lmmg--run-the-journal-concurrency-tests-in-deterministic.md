---
# quickfix-review-nvim-lmmg
title: Run the journal concurrency tests in deterministic simulation
status: completed
type: epic
priority: normal
created_at: 2026-11-18T17:40:07Z
updated_at: 2026-11-22T18:50:13Z
---

## Review

**Decision: Test two Neovims saving review comments to the same files at once, in a simulated run that repeats exactly.**

- Generated tests drive two Neovims plus an outside program, such as git, that edits the comment files.
- A failing test prints a number that reruns it with the same order of saves, loads and outside edits.
- The plugin you run behaves as today: it still uses real files and real locking.

**Breaks or can't be undone:** nothing.

**My choices, unconfirmed:** A failed run prints which Neovim or outside edit touched which file, step by step.

**Background.** `test/gen_journal.lua` (`history`) generates Neovim and Git steps [E1]; every step writes the bytes itself, not through the plugin's saving code [E2]. `test/test_reader.lua` (the `races` property) runs some Git steps before one of a sync's file reads, or right after the sync [E3]. A failing property already prints its seed and generated steps, and `QFR_SEED` replays it [E4]; what is new is the order of single file operations and the plugin's own saves.

## Subtasks

| Bean | Scope | Workable after |
|---|---|---|
| quickfix-review-nvim-xqhy | Let tests stand in for journal reads | quickfix-review-nvim-njq9 |
| quickfix-review-nvim-wpiv | Simulated files; repeatable outside edits while comments load | quickfix-review-nvim-xqhy |
| quickfix-review-nvim-4g2z | Let one test run two Neovims side by side, each with its own `journal.lock` turn and its own comment ids and timestamps | Now |
| quickfix-review-nvim-y8pj | Let tests stand in for the files the plugin saves comments to and the lock files | quickfix-review-nvim-xqhy |
| quickfix-review-nvim-y4uh | Two Neovims saving comments at once | quickfix-review-nvim-wpiv, quickfix-review-nvim-y8pj, quickfix-review-nvim-4g2z |
| quickfix-review-nvim-9h0e | Compare full comment records with the independent oracle | Now |
| quickfix-review-nvim-4dx6 | Move the current save, load and restart tests onto the simulation | quickfix-review-nvim-y4uh, quickfix-review-nvim-9h0e |
| quickfix-review-nvim-jd7b | Check journal recovery when a simulated process is killed | quickfix-review-nvim-y4uh, quickfix-review-nvim-4dx6 |

## Shared boundaries

The simulator owns file operations, their timing, and process identity, including the clock and random draws that stamp each saved event [E6]. Production code owns event encoding, append placement, sealing, reading, and replay. External edits act on tracked paths and bytes.

## Acceptance

- [ ] Two production plugin instances can interleave writes and syncs, including a segment seal, against the same simulated files.
- [ ] A seeded run can repeat an external replacement during a read and print the interleaving on failure.
- [ ] The reader and restart properties compare full comment records with an independent oracle.
- [ ] A seeded kill and restart preserves every completed operation and recovers from interrupted writes.
- [ ] The real-process tests still exercise real filesystem and lock behavior [E5].

---

The crash model surfaced two production findings tracked separately in quickfix-review-nvim-bccp and quickfix-review-nvim-gbg3.

## Evidence

### Code

**E1.** `test/gen_journal.lua` every step kind is taken by Neovim (`add`, `update`, `delete`, `torn`, `complete`, `seal`) or by Git (the rest of `M.KINDS`, plus `rewrite_back`, generated only when a test asks for it).

**E2.** `test/gen_journal.lua` every step writes with `io.open` and libuv (`uv.fs_rename`, `uv.fs_open`, `uv.fs_write`) only, never through the plugin's store, journal or `log.append`.

**E3.** `test/test_reader.lua` the `races` property arms the recorder with about half the Git steps, to run before a chosen `file.read` call of the next sync, or after the sync if that read did not occur.

**E4.** `test/gen_journal.lua` `check` on a failure raises `<name>: failed on seed <n> (QFR_SEED=<n> replays it)` followed by that seed's steps, and runs only seed `QFR_SEED` when it is set.

**E5.** `test/test_sealing.lua` the test `two Neovims appending while sealing lose and duplicate nothing` starts child Neovims with `vim.system`; `test/test_lock.lua` takes the lock from child processes.

**E6.** `lua/quickfix-review/log.lua` `event` forms each event's eid from a per-process `uv.random` nonce and its ts from `uv.gettimeofday`.
