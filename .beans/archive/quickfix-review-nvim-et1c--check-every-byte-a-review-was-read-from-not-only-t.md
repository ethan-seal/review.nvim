---
# quickfix-review-nvim-et1c
title: Check every byte a review was read from, not only the last 256, before a checkpoint or a move-on
status: completed
type: bug
priority: normal
created_at: 2026-11-15T03:59:00Z
updated_at: 2026-11-18T03:13:40Z
parent: quickfix-review-nvim-xeal
blocked_by:
    - quickfix-review-nvim-1cz5
    - quickfix-review-nvim-koex
---

## Review

**Symptom**: after git rewrites a review file in place, every later start can show the old comments.

**Decision: before writing a checkpoint or moving on to the next review file, check every byte read, not only the last 256.**
- A stale cache: a checkpoint can pair old comments with the new hash.
- After such a rewrite the new comments are shown; otherwise nothing changes.

| Situation | What you'll see |
|---|---|
| a rewrite in place more than 256 bytes back, then Neovim moves on to the next file | the review reloads with the new comments |
| that rewrite, then `:ReviewSave` | `Could not write a checkpoint in <checkpoints dir>: no checkpoint written: <file> was rewritten` [E3]; the old comments stay until `:ReviewLoad` [E5] or a restart |
| that rewrite, then more comments or a quit | no checkpoint, no message [E4]; the next start shows the new ones |
| that rewrite, then your comment fills the file | `could not seal <path>: the new segment could not be read`; the next sync reloads |

**Breaks or can't be undone:** nothing.

**Not in this bean:** checkpoints written before this change (not planned); a file rewritten after Neovim moved on (quickfix-review-nvim-wuij). Built on the reader (quickfix-review-nvim-giyp, quickfix-review-nvim-1cz5) and `rewrite_before` (quickfix-review-nvim-koex).

**My choices, unconfirmed:** `:ReviewSave` reports and does not reload; a sync alone does not notice the rewrite.

**Root cause**: before a checkpoint or a move-on hashes a segment, only its inode, length and last 256 bytes are checked [E1]. A rewrite further back passes, the hash is of the new bytes, and every later start accepts it [E2].

**Reproduction**: seal segment 1 with comment "one" over 256 bytes from its end, delete the checkpoints, restart with `rewrite_before` writing "ONE" before the move-on's `file.read` of segment 1 (the 3rd) → "one" is shown, before and after another restart.

**Expected**: "ONE" both times.

## The edit

### Commit 1: Pin checkpoints and move-ons before checking every byte

Tests only; they pass before and after commit 2 (see Verify).

### Commit 2: Check every stretch before a checkpoint or a move-on

`lua/quickfix-review/store/reader.lua`: the reader keeps a hash of each stretch of its current segment (the bytes between two of its stops, as `R.stretches`), and checks them all against a whole read before that read's hash is recorded. A move-on is giyp's step with a next segment.

- **Recording.** Wherever the reader's position is set or moves within a segment, it records the stretch covered, hashed from the bytes parsed there; at a checkpoint, the first stretch is the prefix the checkpoint verified (Rules 1 and 2). A stretch whose hash cannot be taken makes the step `'stale'`.
- **The move-on** checks every stretch against its whole read of the segment before it changes anything; a mismatch is `'stale'` (Rule 3).
- **`reader.prefix`** checks every stretch against its read; a mismatch is `<path> was rewritten`, which `write_checkpoint` reports as it does today [E3]. Once all pass it replaces them with one stretch, so their number stays bounded.
- **Untouched:** a step with no next segment checks only the last 256 bytes. `journal.lua` does not change.

## Why it holds

**Property:** a hash goes into a checkpoint, or is kept for a sealed segment, only when it is of the bytes whose lines are the comments shown.

```
start   read 2 of seg 1: "one" parsed and shown     stretch [0, a) = sha("…one…")
                                                    git rewrites "one" as "ONE" in place
        read 3 of seg 1, the move-on's: tail equal; sha of [0, a) differs
        → 'stale', nothing kept; the load starts again and parses "ONE"
```

- **Rule 1, the stretches tile the segment up to the position.** Each starts where the last ended; `prefix` replaces them with one over the same range; a move-on starts again at 0. No byte read is outside a stretch.
- **Rule 2, a stretch is of bytes applied.** Its hash is cut from the read its events were parsed from, or is a prefix that a checkpoint's verification or `prefix` just matched.
- **Rule 3, check before recording.** The move-on and `prefix` compare every stretch with the read they are about to hash, and record nothing on a mismatch.

**Not covered:** a sha256 collision.

## Verify

### Tests

The reader, sealing and checkpoint tests.
```sh
scripts/test.sh test/test_reader.lua test/test_sealing.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) no rewrite: `:ReviewSave`, a quit and a move-on each write a checkpoint → the next start loads it and shows the same comments
- [ ] (commit 1) a rewrite within the last 256 bytes read, then a sync → the review reloads
- [ ] (commit 2) the Reproduction → "ONE" after the load, and after a quit and restart
- [ ] (commit 2) moving on: rewrite the segment being written more than 256 bytes back, write `000002.jsonl` as another Neovim would, sync → the review reloads and shows the rewritten comments
- [ ] (commit 2) `:ReviewSave` after the same rewrite → its message holds `no checkpoint written:` and `was rewritten`, no new checkpoint file, and the old comments are still listed; then a quit writes none either, and a restart shows the rewritten comments
- [ ] (commit 2) sealing after the same rewrite: with `segment_max_bytes` lowered, add a comment → the `could not seal` WARN, and the next sync shows the rewritten comments
- [ ] (commit 2) property, over `test/gen_journal.lua` histories with a new git kind (rewrite bytes in place anywhere before the read position): after any history, a quit and a restart show the oracle's comments

### Manual

- [ ] Remove the move-on's stretch check, run `scripts/test.sh test/test_reader.lua test/test_sealing.lua` → the Reproduction test fails; restore it. Not a test: it needs a temporary edit to the code under test.

### Code review

- Each rule in Why it holds holds in the finished code: every assignment to `R.stretches` is in `reader.new`, a step's commit, or `prefix` after all of its checks, and the move-on's check is above the step's first assignment.

## Other steps

- [ ] (commit 2) The comment above the reader's steps states the property and Rules 1 to 3.
- [ ] (commit 2) `docs/journal.md`: where it describes reading the journal, one sentence: a rewrite in place is told from an append by the last 256 bytes read at each sync, and by every byte read at a checkpoint and at a move-on.

## Do not

- Do not replace the stretches anywhere but after `prefix`'s checks (breaks Rule 2): a stretch recorded over bytes no read has matched lets a rewrite through, silently.
- Do not check the stretches in a step with no next segment: it would hash the whole segment on every sync.
- Do not keep the bytes read in place of their hashes: a segment can grow past `segment_max_bytes` when a seal fails.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/journal.lua` current_prefix, before hashing the active segment up to the position for a checkpoint, checks only that the read's inode is the one read, that it is `offset` bytes long, and that its last `TAIL_BYTES` bytes are the ones remembered; `TAIL_BYTES` is 256.

**E2.** `lua/quickfix-review/store/checkpoint.lua` load accepts a checkpoint whose prefix sha matches the bytes of its segment up to its offset and whose sealed segments' sizes and shas match the files, and returns its stored state.

**E3.** `lua/quickfix-review/store/journal.lua` write_checkpoint returns `'no checkpoint written: ' .. err` when the prefix cannot be taken, and `lua/quickfix-review/store.lua` save reports a failed checkpoint as `'Could not write a checkpoint in ' .. loc.checkpoints .. ': ' .. err`.

**E4.** `lua/quickfix-review/store.lua` flush (called at quit) calls `journal.flush()` and discards its result; `lua/quickfix-review/store/sync.lua` discards the result of the checkpoint it writes when one is due.

**E5.** `lua/quickfix-review/store.lua` reload (`:ReviewLoad`) syncs with `{ full = true }`, and `lua/quickfix-review/store/journal.lua` load replays with no checkpoint then.
