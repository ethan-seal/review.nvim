---
# quickfix-review-nvim-xeal
title: Read the journal so the review shown matches the files on disk while git rewrites them
status: completed
type: epic
priority: normal
created_at: 2026-11-16T22:23:30Z
updated_at: 2026-11-18T03:25:59Z
---

## Review

**Decision: read the review's files so that what Neovim shows always matches the bytes on disk, even while git rewrites them.**
- A family of TOCTOU (time-of-check to time-of-use) races and stale caches between the journal's reads and git (checkout, merge, rebase, stash pop).
- Each subtask fixes one way old or partial comments get shown, and adds a refusal or a reload where today comments go missing or go stale.
- Nothing else changes: the journal's format, checkpoints' format and every command stay as today.

**Breaks or can't be undone:** nothing

**Background.** The journal is read in `lua/quickfix-review/store/journal.lua` (`read_tail` for a sync, `replay` for a start-up), with checkpoints checked in `lua/quickfix-review/store/checkpoint.lua`. Today each looks at a file several times by path and keeps facts from different looks. The arc first makes one read whole-or-error, then checks checkpoints and sync steps against one read each, moves start-up onto the same reader, and finally checks every byte read and every sealed segment's stat.

## Subtasks

In dependency order.

| Bean | What | Files touched | Workable today |
|---|---|---|---|
| quickfix-review-nvim-koex | test helper `rewrite_before`: rewrites a file in place before the nth call | `test/init.lua` | yes |
| quickfix-review-nvim-ku5u | seeded generator of journal histories, oracle and runner for property tests | `test/gen_journal.lua`, `test/run.lua` | yes |
| quickfix-review-nvim-f4bv | 1: a read of a review file is whole or an error | `log.lua`, `store/segment.lua`, `store/journal.lua`, `file.lua` | yes |
| quickfix-review-nvim-ghjn | 2: verify a checkpoint against one read; reuse a hash only while its stat identity holds | `store/checkpoint.lua`, `store/segment.lua`, `store/maintenance.lua` | after f4bv, koex |
| quickfix-review-nvim-giyp | 3: the read position moves into a reader whose step changes nothing unless it completes | `store/reader.lua`, `store/journal.lua`, `store/sync.lua` | after ghjn, ku5u |
| quickfix-review-nvim-1cz5 | 4: start-up replays through the reader, and loads again when the journal changes under it | `store/journal.lua`, `store/reader.lua`, `store/checkpoint.lua`, `store/migrate.lua`, `store/adopt.lua` | after giyp, koex |
| quickfix-review-nvim-et1c | 5: check every byte read, not only the last 256, before a checkpoint or a move-on | `store/reader.lua`, `store/journal.lua`, `store/checkpoint.lua` | after 1cz5, koex |
| quickfix-review-nvim-wuij | a running Neovim reloads when git rewrites a sealed segment | `store/reader.lua`, `store/journal.lua`, `init.lua` | after et1c, koex |

## Shared hazards

- Keep nothing about a file from a different open than the one its events were parsed from: inode, size, tail and hash all come from the same read.
- A failed or stale step assigns nothing, so the next sync looks again.
- Race tests force their interleaving with `rewrite_before` (quickfix-review-nvim-koex) or the generator (quickfix-review-nvim-ku5u), never with sleeps.

## Acceptance

- [ ] A git checkout, merge, rebase or stash pop that rewrites, replaces or removes a review file, before or during a start-up or a sync, never leaves Neovim showing comments that are not in the files on disk after the next sync.
- [ ] No checkpoint pairs comments with a hash of bytes they did not come from.
- [ ] A short read or failed stat is a refusal with a message, never missing comments.
- [ ] `docs/journal.md` describes how a rewrite in place is told from an append.
