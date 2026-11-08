---
# quickfix-review-nvim-wuij
title: Reload when git rewrites a sealed segment under a running Neovim
status: todo
type: bug
created_at: 2026-11-08T04:47:01Z
updated_at: 2026-11-08T04:47:01Z
---

**Symptom**: after a `git merge`, `checkout`, `reset` or `stash pop` that rewrites only a sealed segment (any `events/00000N.jsonl` below the active one), a running Neovim keeps showing the old review until restart. The README promises "a running Neovim picks it up on its next sync" (README.md:180).
**Root cause**: `journal.read_tail` (lua/quickfix-review/store/journal.lua:263) only checks the active segment (`synced.path`: inode, size, last `TAIL_BYTES`). Sealed segments are assumed immutable once read. Checkpoints and `.refs` already catch the change on the next load by hash (`synced.sealed`, `checkpoint.load`), so only the live instance misses it.
**Reproduction**: in an in-repo review with `segment_max_bytes = 1`, add two comments (seals segment 1), then rewrite `events/000001.jsonl` as git would (write a new file with one more add event, rename it over the old one), keeping `000002.jsonl` byte-identical. `store.all()` in the same Neovim still lists the old comments.
**Expected**: the next sync (CursorHold, FocusGained, BufEnter, any store call that syncs) sees the sealed segment changed and reloads the journal (`stale`), which re-verifies checkpoints by hash and rebuilds them.

**Decision: stat every sealed segment on each `read_tail` and compare with the stat recorded before its bytes were read.** `{ ino, size, mtime.sec, mtime.nsec }` per segment number, in a new `synced.sealed_stat`. Any difference, or a missing file, returns `stale`. No git hook: hooks aren't tracked, so they would need installing per clone, and they miss `reset` and `stash pop`.

## The edit

1. `journal.lua`: a helper `local function stat_key(path)` returning the `{ ino, size, sec, nsec }` of `uv.fs_stat(path)`, or nil.
2. `M.replay` (journal.lua:188): after `M.inspect` and **before** `checkpoint.load` and any `log.read`, record `out.sealed_stat[n] = stat_key(segment.path(events, n))` for each `n` in `j.segs` except the last. `M.load` (journal.lua:229) copies `sealed_stat` with the other fields (add it to the key list at :233); `fresh` (:52) initialises it to `{}`. Document it in the `synced` comment (:28-40).
3. `read_tail`: in the `while has_next` loop (:293), record `synced.sealed_stat[synced.seg]` for the segment being sealed. Use the stat taken by the existing `uv.fs_stat(synced.path)` at the top of `read_tail` (:267), not a fresh one after hashing.
4. `read_tail`: right after the active-segment checks (:268-271), loop `synced.sealed_stat`; if any `stat_key(segment.path(loc.events, n))` differs field-for-field, `return true, nil, false, true`.
5. README.md:180: no change needed, it becomes true. `docs/journal.md`: in the checkout/merge section, replace the sentence saying a running Neovim misses a rewritten sealed segment (if present) with the stat rule.

## Checklist

- [ ] New test in `test/test_storage_dir.lua` (with the union-merge tests, ~:1940-2060): the reproduction above; after the rewrite, `store.all()` lists the new comment with no restart, and no WARN/ERROR is notified.
- [ ] New test: a sealed segment replaced by a byte-identical copy (new inode) reloads once and lists the same comments (no false error, no duplicate).
- [ ] New test: when nothing changed, a sync does not reload: count `M.load`/`replay` calls (wrap it) across 3 syncs, expect 0.
- [ ] Negative check: drop the step-4 loop locally and the first test fails.
- [ ] `scripts/test.sh` all green.

## Do not

- Do not take the stat after hashing or reading a segment: a rewrite landing between the read and the stat would be recorded as the baseline and never noticed. Stat first.
- Do not compare mtime alone: git can preserve an mtime within a second and inodes get reused; compare all four fields.
- Do not re-hash sealed segments on every sync: one `fs_stat` each is the budget (a sync runs on every CursorHold/BufEnter).
- Do not try to apply the changed sealed segment incrementally: return `stale`, the full reload already handles it.
