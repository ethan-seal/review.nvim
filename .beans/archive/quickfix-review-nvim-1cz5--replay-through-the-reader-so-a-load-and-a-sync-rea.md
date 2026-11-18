---
# quickfix-review-nvim-1cz5
title: Replay through the reader, so a load and a sync read the journal the same way
status: completed
type: task
priority: normal
created_at: 2026-11-15T03:59:00Z
updated_at: 2026-11-18T02:57:24Z
parent: quickfix-review-nvim-xeal
blocked_by:
    - quickfix-review-nvim-giyp
    - quickfix-review-nvim-koex
---

## Review

**Symptom**: when the journal changes while Neovim is starting, the first sync can raise `bad argument #1 to 'fs_stat'`, or the old comments are shown and a checkpoint hides the new ones at every later start.

**Decision: start-up reads the journal through the same reader a sync uses, and starts again when the journal changes under it.**
- Two TOCTOU (time-of-check to time-of-use) races between start-up and another writer.
- A journal that changes while it loads is loaded again.
- Fourth of five refactors of the journal's reading; other starts are as today.

| Situation | What you'll see |
|---|---|
| another Neovim starts a new segment and checkpoints in it during start-up | the review loads from that checkpoint and shows every comment |
| a git checkout rewrites a sealed segment in place, near its end, during start-up | the load starts again and shows the new comments, now and later |
| the journal changes during three loads in a row (a long rebase) | `<events dir> kept changing while it was read; the review will not be modified until the file is fixed` |

**Breaks or can't be undone:** nothing

**Not in this bean:** a rewrite in place further back than the last 256 bytes read (quickfix-review-nvim-et1c).

**My choices, unconfirmed:** at most 3 tries of a load; the message `<events dir> kept changing while it was read`.

**Root cause**: `journal.replay` (`lua/quickfix-review/store/journal.lua`) reads only the segments listed before it chose a checkpoint [E1]:

```
start-up                                      another Neovim
  inspect            lists segments 1..2
                                              creates segment 3, checkpoints in it
  checkpoint.load    accepts it: segment 3 exists
  replay             reads no segment: the position has no path
first sync
  fs_stat(nil)       bad argument #1 to 'fs_stat'
```

It also hashes each sealed segment from a second read [E2], and reads the lines after a checkpoint through another read than the one that checked its prefix [E3].

**Reproduction**: with `segment_max_bytes = 1`, add comments until a checkpoint is in segment 3; move `000003.jsonl` aside; restart with `checkpoint.list` wrapped to move it back; `store.all()` → the Symptom's error.

**Expected**: no error; every comment is listed and `journal.position().seg == 3`.

## The edit

### Commit 1: Pin start-up before moving it

Tests only, in `test/test_sealing.lua`: what a restart, `migrate` and `adopt` get from a replay, green before and after commit 2 (see Verify).

### Commit 2: Replay through the reader

A load is a try, repeated while the journal changes: choose a verified checkpoint, build a reader at it, read to the end.

- **`checkpoint.verify`** (`lua/quickfix-review/store/checkpoint.lua`) reads its segment whole, not up to the offset, so `at.snap` also holds the lines after the checkpoint (Rule A). A segment shorter than the offset is still `'past the end of the journal'`, and the prefix sha is of the bytes before the offset.
- **`reader.new(events, journal_id, at, sink)`** (`lua/quickfix-review/store/reader.lua`) replaces quickfix-review-nvim-giyp's constructor and its refusal. With `at`, a verified checkpoint, the reader starts there and takes the lines after it from `at.snap` as a step would: checked, the cursor moved, then sunk. With `at` nil it starts at segment 1, from one read whose header must be of `journal_id`. It returns the reader; `'stale'` (segment 1 missing or of another journal), on which `replay` tries again; or `nil, err`, which `replay` returns.
- **`journal.replay(events, checkpoints, ids, records)`** keeps its signature. A try is `inspect` (its checks only), the newest checkpoint `checkpoint.load` accepts, `reader.new`, then `reader.read` (Rule B). Each try has its own state, sink, and id and record tables, copied into the caller's only when it succeeds (Rule C). The third stale try returns `nil, events .. ' kept changing while it was read'`. The result carries the reader in place of the position fields; `state`, `imports`, `ids` and `records` keep their meaning for its other callers [E4][E5].
- `load` takes the review in memory from a `replay` that succeeded, and from nothing else. `hash_read`, `tail_at` and the stranded comment above them go.

## Why it holds

**Property:** after a load, the comments in memory are the complete lines of exactly the bytes the reader says it has read, so no checkpoint written from it pairs old comments with new bytes.

```
try 1   reader.new    reads segment 1, sinks "one"
                                              git rewrites "one" as "ONE" in place
        reader.read   the move-on reads segment 1 whole: not the cursor's
                      last 256 bytes → 'stale'
try 2   a new state and reader read "ONE"; load takes this try
```

- **Rule A, a checkpoint and the lines after it are one read.** `verify` checks the prefix of `at.snap`, and `reader.new` parses the rest of the same snap. Covers a segment replaced between the check and the read.
- **Rule B, segments are found by reading them.** The reader starts in the checkpoint's own segment and moves on while a next one can be read, so a segment created after `inspect` is read like any other. Covers the Reproduction.
- **Rule C, a try is kept whole or not at all.** Each try builds its own state, reader and tables, and only a try whose `reader.read` returned `true` reaches `load` or the caller's `ids` and `records`. Covers try 1.

## Verify

### Tests

Start-up, sealing and the reader.
```sh
scripts/test.sh test/test_sealing.lua test/test_reader.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) a restart with a checkpoint in segment 2 and lines after it shows every comment, and `journal.position()` names the last segment
- [ ] (commit 1) a restart with no checkpoint (`opts.full`) shows the same comments as one from a checkpoint
- [ ] (commit 1) `migrate`'s and `adopt`'s replays of a journal return the same `state`, `ids` and `records` as a fixture taken before commit 2
- [ ] (commit 2) a checkpoint past the listed segments: the Reproduction → Expected
- [ ] (commit 2) a sealed segment rewritten at start-up: seal segment 1 (comment "one"), delete the checkpoints, and restart with `test_helper.rewrite_before(file, 'read', seg1, seg1, bytes, 3)` (quickfix-review-nvim-koex; the 1st `file.read` of segment 1 is `inspect`'s header, the 2nd `reader.new`'s, the 3rd the move-on's) rewriting "one" as "ONE" within its last 256 bytes → "ONE" is shown; after a quit, which writes a checkpoint, and another restart, still "ONE"
- [ ] (commit 2) the journal always changing: wrap `reader.read` to return `'stale'` → the load fails with `kept changing while it was read`, after 3 calls of the wrapper
- [ ] (commit 2) one read at a checkpoint: during a restart from a checkpoint, its segment is read whole once before the first sync, besides `inspect`'s header read
- [ ] (commit 2) a stale try leaves no ids: `migrate`'s replay, with the first `reader.read` made `'stale'` after `reader.new` sank a comment → `ids` and `records` hold each comment once

### Manual

- [ ] In `replay`, take a `'stale'` from `reader.read` as success and run `scripts/test.sh test/test_sealing.lua` → "a sealed segment rewritten at start-up" fails, showing "one"; restore it. Not a test: it needs a temporary edit to the code under test.

### Code review

`lua/quickfix-review/store/journal.lua` and `lua/quickfix-review/store/reader.lua` name neither `hash_read` nor `tail_at`.
```sh
grep -cE "hash_read|tail_at" lua/quickfix-review/store/journal.lua lua/quickfix-review/store/reader.lua
```
```expect
lua/quickfix-review/store/journal.lua:0
lua/quickfix-review/store/reader.lua:0
```

- Rules A, B and C each hold in the finished code.
- `load` assigns nothing from a `replay` that returned an error.

## Other steps

- [ ] (commit 2) The property and Rules A, B and C are in a comment above `journal.replay`.

## Do not

- Do not read the lines after a checkpoint with a new `file.read`: they would be from a file the prefix was not checked on (Rule A).
- Do not reuse a state or reader from a try that went stale: it holds lines of bytes that no longer exist (Rule C).
- Do not walk `inspect`'s list of segments to read the journal: a segment created after the list is missed (Rule B).

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/journal.lua` `replay`, then the first sync:
1. `replay` calls `inspect`, which lists the segments, before `checkpoint.list`.
2. It takes the first checkpoint `checkpoint.load` accepts; `lua/quickfix-review/store/checkpoint.lua` `load` requires the checkpoint's segment to exist on disk, not to be in that list.
3. It reads only the listed segments at or past the checkpoint's, and sets the position's path, inode and offset only in that loop.
4. `read_tail` starts with `uv.fs_stat` of the position's path.

**E2.** `lua/quickfix-review/store/journal.lua` `replay` parses each segment with `log.read`, then sets the sealed entry from `hash_read`, which reads the file again and checks only its inode and that it is no shorter.

**E3.** `lua/quickfix-review/store/checkpoint.lua` `load` checks the checkpoint's prefix on its own read of the segment, and `lua/quickfix-review/store/journal.lua` `replay` reads the lines after it with a separate `log.read`.

**E4.** `lua/quickfix-review/store/migrate.lua` and `lua/quickfix-review/store/adopt.lua` use only the `state`, `imports`, `ids` and `records` fields of what `journal.replay` returns.

### Lists

**E5.** `journal.replay` is called from `lua/quickfix-review/store/migrate.lua` and `lua/quickfix-review/store/adopt.lua`, besides `load`.
```sh
grep -rln "journal.replay(" lua | sort
```
```expect
lua/quickfix-review/store/adopt.lua
lua/quickfix-review/store/migrate.lua
```
