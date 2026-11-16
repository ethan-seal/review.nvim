---
# quickfix-review-nvim-ohkb
title: Hash a sealed segment from the bytes the review was read from, not a second read
status: scrapped
type: bug
priority: normal
created_at: 2026-11-14T23:29:20Z
updated_at: 2026-11-15T03:59:22Z
blocked_by:
    - quickfix-review-nvim-koex
    - quickfix-review-nvim-tjhb
---

## Review

**Decision: a checkpoint records an older segment's hash only when the bytes it hashed still hold, unchanged, the bytes the review was just read from, and the newest segment's last 256 bytes are remembered from those bytes, not a second read; otherwise no checkpoint is written until the next load.** Today a rewrite in that moment is baked into every later checkpoint.

| Situation | What you'll see |
|---|---|
| git (or any tool) rewrites an older segment, keeping its inode, at the moment Neovim reads it at start-up, then you quit | today: every later start shows the comments from before the rewrite, until the checkpoints are deleted. After: the next start shows the rewritten comments |
| the same while a sync moves on from a segment another Neovim just sealed, when the rewrite is in the bytes that sync read or the 256 bytes before them | the same as the row above |
| git rewrites the last 256 bytes of the newest segment at the moment Neovim loads it | today: the old comments until the checkpoints are deleted. After: the next sync reloads and shows the rewritten ones |
| `:ReviewSave` after either race, for the rest of the session unless the review is reloaded for another reason | `Could not write a checkpoint in <dir>: no checkpoint written: segment 1 was not hashed` (today's message for an unhashed segment) |
| nothing rewritten | checkpoints are written as today |

**Breaks or can't be undone:** nothing. The checkpoint format is unchanged.

**Not in this bean:** a running Neovim noticing a rewritten older segment and reloading (quickfix-review-nvim-wuij, which relies on checkpoints rejecting a changed segment by hash, the property this bean restores). A rewrite of the newest segment more than 256 bytes before where Neovim has read to: today's limit of its check, which this bean keeps (not planned). Dropping checkpoints already written with a wrong hash before this fix (not planned: deleting `checkpoints/` recovers). The crash when another Neovim seals a segment during start-up (quickfix-review-nvim-tjhb, which this bean is blocked by).

**My choices, unconfirmed:** that a failed check writes no checkpoint (and so `:ReviewSave` reports the existing "was not hashed" error) instead of reloading the review.

**Symptom**: after a same-inode rewrite of a sealed segment that lands between Neovim reading it and hashing it, the checkpoint written on exit pairs the old comments with the new file's hash. Every later start loads that checkpoint and never shows the new bytes.

**Root cause**: `journal.replay` (`lua/quickfix-review/store/journal.lua`) reads a sealed segment with `log.read`, then hashes it for `out.sealed[n]` with `hash_read`, which reads the file a second time. `hash_read` checks only that the inode is the same and the file is no shorter, so a rewrite that keeps the inode (in place, or a git checkout given the freed inode number back) is hashed as the new bytes. `load` copies `sealed` into `synced.sealed`, and `flush` on exit (`since.events > 0` after a replay) writes a checkpoint with the old state and that hash. `checkpoint.load` accepts a sealed segment whose size and sha match the stored ones, so the next start loads the old state. `read_tail` takes `synced.sealed[seg]` the same way when it moves on to the next segment, after its last `read` of that segment.

**Reproduction**: `/tmp/claude-1000/-home-ethans-Programming-quickfix-review-nvim/fb1b7683-c444-4aae-9cbc-ac1276599b6e/scratchpad/gap2/repro.lua`, run with `scripts/test.sh <path to it, relative to the repo root>`. It seals segment 1 (comment "one"), deletes the checkpoints, and restarts with `segment.read_fd` wrapped so that its first call on segment 1 (from `hash_read`, after `log.read`) rewrites "one" as "ONE" in place. It prints `after load: one,two`, `cp sealed[1] == sha(B): true`, `after 2nd restart: one,two`, `full replay: ONE,two`. The control, which makes the same rewrite after the load, prints `control after restart: ONE,two`.

**Expected**: the checkpoint written after such a race is never one that hides the new bytes: the next start shows "ONE".

## Rests on

`lua/quickfix-review/store/journal.lua` replay hashes a sealed segment after reading it.
```sh
grep -cF "out.sealed[n] = hash_read(path, res.ino, res.offset)" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` read_tail hashes the segment it moves on from after reading it.
```sh
grep -cF "synced.sealed[synced.seg] = hash_read(synced.path, synced.ino, synced.offset)" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` hash_read checks only the inode and the length of what it reads.
```sh
grep -cF "if not data or st.ino ~= ino or #data < offset then return nil end" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` write_checkpoint refuses when a sealed segment has no hash.
```sh
grep -cF "' was not hashed'" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` flush writes a checkpoint whenever events were read since the last one.
```sh
grep -cF "if synced.since.events == 0 and not force then return true, nil end" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/init.lua` flushes on exit.
```sh
grep -cF "callback = function() store.flush() end" lua/quickfix-review/init.lua
```
→ prints `1`

`lua/quickfix-review/store/checkpoint.lua` load accepts a sealed segment whose size and sha match the stored ones.
```sh
grep -cF "if not h or h.size ~= e.size or h.sha ~= e.sha then return nil, 'content changed' end" lua/quickfix-review/store/checkpoint.lua
```
→ prints `1`

`lua/quickfix-review/log.lua` read returns no bytes, only events and positions.
```sh
grep -cF "local result = { events = {}, offset = from, lines = lines, ino = stat and stat.ino }" lua/quickfix-review/log.lua
```
→ prints `1`

`lua/quickfix-review/store/checkpoint.lua` load does not return the prefix hash it checked.
```sh
grep -cF "lines = type(doc.lines) == 'number' and doc.lines or 0, refs = refs, sealed = sealed," lua/quickfix-review/store/checkpoint.lua
```
→ prints `1`

## Why it holds

**Property:** every hash in `synced.sealed[n]` for `n < synced.seg`, and the baseline `synced.tail`, are of the bytes the state was built from: the hash of the whole file, the tail of the active segment's `[0, offset)`. It assumes the checkpoint the replay started from was itself written under this property, its `sealed` and its `prefix_sha` both.

```
replay   checkpoint.load reads seg 1 [0, 40) as P (sha = prefix_sha)   state from checkpoint
         log.read reads seg 1 [40, 62) as D                           state += D's events
         ... seg 1 rewritten in place, or grown by a line ...
         hash_read reads seg 1 again as H                              H[0,40) ≠ P, or H[40..] ≠ D → nil
quit     flush → write_checkpoint: "segment 1 was not hashed" → no checkpoint

load     log.read reads seg 2 (active) [0, 300) as D2                  state += D2's events
         ... seg 2 rewritten in place near 290 ...
         synced.tail = tail of D2 (not a fresh read)                    the next sync's tail check fails → reload
```

- **Rule A, the whole file is what was read:** `hash_read` returns nil unless `H:sub(from + 1)` equals all the bytes the caller's last `log.read` returned, from `from` on (so `#H` is `from` plus their length). Covers a segment replayed from byte 0 entirely, and everything from `from` on in the other two cases.
- **Rule B, a checkpoint's prefix is the one checked:** for the segment a replay started mid-way from a checkpoint, `hash_read` also returns nil unless `H:sub(1, from)` equals the prefix bytes `checkpoint.load` checked against `prefix_sha`. Covers `[0, from)` in replay.
- **Rule C, the tail is taken from the bytes read:** `synced.tail` is always `tail_of(s, pos)` of the active segment's own consumed bytes, where `s` is the string below and `pos` is the length of its consumed part (`#<what precedes the read> + res.offset - from`, never `#s`: `bytes` runs past the last `\n`), never a fresh read of the file: in `load`, the checkpoint's prefix followed by the bytes `replay` read when the active segment is the checkpoint's segment, and only the bytes read otherwise; in `read_tail`, the previous tail followed by the bytes just read when the read continues the same segment, and only the bytes read for a segment read from 0 in the move-on loop. A replay always reads the last segment it listed (quickfix-review-nvim-tjhb), so the load case always has bytes read. At the move-on, `hash_read` also returns nil unless `tail_of(H, from)` equals the tail checked at the top of the same call. Covers the `TAIL_BYTES` before the last read only at the move-on; elsewhere the bytes before `from` are checked only up to the top-of-call tail check (or `checkpoint.load`'s prefix read), and once a read consumes 256 bytes or more the new tail is all its own bytes. It also makes `current_prefix`'s tail check compare against true bytes.
- **Rule D, no hash, no checkpoint:** a failed check assigns nil to `synced.sealed[n]`, clearing any earlier value (such as the one `seal_if_due` took from `write_refs`), and `write_checkpoint` already refuses then. Covers what the state holds after a failed check until the next load rebuilds it.

**Not covered:** the active segment outside its last `TAIL_BYTES` before `synced.offset` is checked only by size and inode, as today. A rewrite there that leaves the file no shorter, or a replacement that is given the freed inode number back, is not caught, nor, in a load, a rename over it under a new inode between `checkpoint.load` and `log.read` (`synced.ino` comes from `log.read`); in particular a rewrite of the 256 bytes before `from` made after the top-of-call check by a read that consumes 256 bytes or more, and if `current_prefix` or the move-on then hashes it, the new hash is recorded with the old state: the bean's symptom, on every later start until the checkpoints are deleted. At the move-on, Rules A and C cover only the bytes from `from` on and the `TAIL_BYTES` before `from`.

## The edit

`hash_read` (`journal.lua`) takes `(path, ino, from, bytes, check)`, where `bytes` and `check` are optional until commit 3, and `check` is nil, `{ prefix = ... }` (Rule B) or `{ tail = ... }` (Rule C). It returns `{ size, sha }` of the whole file only when the inode matches, the file is at least `from` bytes long (today's length check, kept for the call that passes no `bytes`), Rule A holds (when `bytes` is given) and `check` holds; nil otherwise. It stays a single `segment.read_fd`.

### Commit 1: Extract tail_of for the bytes before a read position in journal.lua

- Add `local function tail_of(data, pos)` next to `tail_at`, returning `data:sub(pos - math.min(pos, TAIL_BYTES) + 1, pos)`.
- `current_prefix` compares `tail_of(data, synced.offset)` with `synced.tail` in place of `data:sub(-TAIL_BYTES)`. No behaviour change; `tail_at` stays as it is.

### Commit 2: Check a replayed sealed segment's hash against the bytes just read and the checkpoint prefix

- `log.read` (`lua/quickfix-review/log.lua`): also return `bytes`, the data its `fs_read` returned from `from` (which can be shorter than the size it stat'ed), including any bytes after the last `\n`.
- `checkpoint.load` (`lua/quickfix-review/store/checkpoint.lua`): also return `prefix`, the bytes it checked against `prefix_sha`.
- `hash_read`: the new signature, with Rules A and B.
- `replay`: pass `from` = 0 and `log.read`'s `bytes` for segments read from 0; for the checkpoint's segment `from_offset`, its bytes and `{ prefix = got.prefix }`.

### Commit 3: Take read_tail's tail and move-on hash from the bytes read

- `replay` also returns `tail`, by Rule C; `load` sets `synced.tail` from it instead of `tail_at`.
- `read_tail`: after each `read`, set `synced.tail` by Rule C instead of `tail_at`. At the move-on, pass `hash_read` the `from` and `bytes` of the last read of the current segment and `{ tail = <the tail checked at the top of this call> }`; a segment read from 0 inside the move-on loop passes `from` = 0 and no check. `bytes` is no longer optional, and the separate length check goes (Rule A implies it).

## Verify

### Tests

The new tests force the rewrite between the read and the hash (or the tail) with `test_helper.rewrite_before` (quickfix-review-nvim-koex) on `segment.read_fd` or `log.read`, which keeps the inode number.
```sh
scripts/test.sh test/test_sealing.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 2) replay race: a sealed segment rewritten in place, or grown by one line, between its read and its hash at start-up, then quit → the next start shows the rewritten comments
- [ ] (commit 2) replay race from a checkpoint: the segment a checkpoint stopped in, sealed later, rewritten in its prefix between the read and the hash → the next start shows the rewritten comments
- [ ] (commit 2) no race at start-up → the checkpoint written on exit has the same sealed hashes as today
- [ ] (commit 3) move-on race: a sync moving from segment 1 to 2 (another writer sealed 1) while 1 is rewritten in place between the read and the hash → `:ReviewSave` reports "segment 1 was not hashed"
- [ ] (commit 3) tail race: the active segment rewritten within its last 256 bytes between the load's read and the end of the load → the next sync reloads and shows the rewritten comments
- [ ] (commit 3) no race at a move-on → `:ReviewSave` writes a checkpoint with the same sealed hashes as today

### Manual

- [ ] Remove Rule A's comparison from `hash_read` and run `scripts/test.sh test/test_sealing.lua` → the replay race test fails. Not a test because it needs the fix undone.

### Code review

- Each rule in Why it holds holds in the finished code, and no caller of `hash_read` passes bytes that were not returned by the read the state was just built from.

## Other steps

- [ ] (commit 2) Put the property and Rules A, B and D in a comment above `hash_read`; (commit 3) add Rule C to it and next to `synced.tail`.

## Do not

- Do not trust `ino` alone in a new check: a git checkout can be given the freed inode number back (the `TAIL_BYTES` comment in `journal.lua` says so).


## Superseded

Split: the second read for the hash and the tail goes in quickfix-review-nvim-giyp and quickfix-review-nvim-1cz5 (one snapshot gives the events, the hash and the tail); checking every byte read, not the last 256, is quickfix-review-nvim-et1c.
