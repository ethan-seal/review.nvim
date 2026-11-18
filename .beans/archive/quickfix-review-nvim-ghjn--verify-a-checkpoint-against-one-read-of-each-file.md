---
# quickfix-review-nvim-ghjn
title: Verify a checkpoint against one read of each file, and reuse a segment's hash only while its stat identity holds
status: completed
type: task
priority: normal
created_at: 2026-11-15T03:59:00Z
updated_at: 2026-11-18T01:46:15Z
parent: quickfix-review-nvim-xeal
blocked_by:
    - quickfix-review-nvim-f4bv
    - quickfix-review-nvim-koex
---

## Review

**Symptom**: If git rewrites a sealed review file to the same size while Neovim starts, the comments from before the rewrite can be shown until the next start.

**Decision: Reuse a hash of a sealed review file only while its inode, size and timestamps are unchanged, not its size alone.**
- A stale cache: the hash was reused on a key, the size, that a rewrite can leave unchanged.
- A start-up that overlaps such a rewrite shows the rewritten comments.
- A checkpoint's own file is also read once to check it, not three times. The checkpoint format, and which checkpoint and files an undisturbed start-up or clean-up uses, stay as today.

| Situation | What you'll see |
|---|---|
| a sealed segment is rewritten to the same size while Neovim starts and tries its checkpoints, newest first | the segment is hashed again, the checkpoint built on the old bytes is skipped, and the rewritten comments are shown |

**Breaks or can't be undone:** nothing

**Not in this bean:** using the one read of the checkpoint's segment for the lines after it too (quickfix-review-nvim-1cz5); noticing a rewrite while Neovim runs (quickfix-review-nvim-wuij).

**My choices, unconfirmed:** none

**Root cause**: A sealed segment's cached hash is reused while its size is unchanged [E1], and one cache serves every checkpoint a start-up tries [E2].

```
start-up  newer checkpoint: hashes segment 1 into the cache, then is refused on segment 2
git       rewrites segment 1, same size
start-up  older checkpoint: segment 1's size matches the cache → old hash → accepted
```

The older checkpoint's state is then shown, and segment 1 is not read again. Separately, a checkpoint's own segment is looked at three times by path, and each look can see a different file [E3].

**Reproduction**: three segments and two checkpoints, both in segment 3; give the newer a wrong hash for segment 2; rewrite a comment in segment 1 to the same size just before the older checkpoint is loaded; restart → the comment shows its text from before the rewrite.

**Expected**: the rewritten text.

## The edit

### Commit 1: Reuse a segment's hash only while its stat identity holds

An observer: one operation's memo of sealed segments' hashes, answering from memory only while a file's stat identity is the one its hash was read under. Its comment says why every field counts [E6] [E7].

- `file.stat_id(path)`: `file.id` of a stat by path, or nil.
- `segment.observer(dir)` → `observe, remember`. `observe(n)` → `{ size, sha, id }` of all of segment `n`, or `nil, err`; `id` is the `snap.id` of the read the sha came from. `remember(n, snap, sha)` records a whole-file read its caller already hashed, for the snapshot GC's `.refs` rebuild.
- It replaces `segment.content_hash` and every `hashes` table [E2] [E4]: `checkpoint.load(path, j, observe)` (a new observer by default), and one observer per `journal.replay`, `checkpoint.gc` and `maintenance.gc`, the last on both sides of its lock.
- Comments describing reuse by size are corrected.

### Commit 2: Split checkpoint.load into decode and verify

`checkpoint.load` reads the file, then runs a pure `decode` and a `verify` that checks the result against one read of its segment.

- `checkpoint.decode(raw, j)` → `doc` or `nil, why`: every check of today's `load` that reads no segment, with today's reasons. With several faults, the reason given may differ from today's.
- `checkpoint.verify(doc, j, observe)` → `at` or `nil, why`. One `file.read` of the segment up to `doc.offset` answers the length, line-start and prefix-hash checks, reasons as today: `past the end of the journal` (also for a missing segment), `mid-line`, `content changed`, and `unreadable segment` for any other failed read. Then, as today, every sealed size by stat, then `observe` for each.
- `at` is today's return plus `prefix_sha`, `snap` (that read) and `id` on each `sealed` entry, for the reader beans.
- `log.at_line_start` is deleted: `load` was its only caller [E5].

## Verify

### Tests

Checkpoint and snapshot GC tests.
```sh
scripts/test.sh test/test_sealing.lua test/test_snapshots.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) a hash is reused only for an unchanged file: `observe(1)` twice → one `file.read`; segment 1 rewritten in place to the same size with other bytes → the next `observe(1)` reads it and returns the new sha
- [ ] (commit 1) a same-size rewrite between two checkpoints at start-up: the Reproduction, with `test_helper.rewrite_before(checkpoint, 'load', <older checkpoint>, <segment 1>, bytes)` (quickfix-review-nvim-koex) → the older checkpoint is not used, and the rewritten comment is shown
- [ ] (commit 2) decode refuses what load refused: a checkpoint with each fault `does not parse`, `not v3`, `stale state_v`, `another journal`, `no position`, `no content hash`, `bad state` → `decode` returns that reason
- [ ] (commit 2) verify checks one read: an offset past the segment, mid-line, or over changed bytes → `past the end of the journal`, `mid-line`, `content changed`, with one `file.read` of that segment each

### Manual

- [ ] (commit 1) The start-up test fails on broken code: make `observe` compare size alone, run `scripts/test.sh test/test_sealing.lua` → that test fails; undo. Done by hand because it checks the test, not the code.

### Code review

No checkpoint code opens the segment more than once.
```sh
grep -cE "at_line_start|read_fd|content_hash" lua/quickfix-review/store/checkpoint.lua
```
→ prints `0`

- `observe` returns a remembered entry only after `file.stat_id(path) == entry.id`, and every entry's `id` is the `snap.id` of the read its sha was taken from.

## Do not

- Do not compare on size, inode or mtime alone when reusing a hash: a rewrite can keep the size [E1], git can be given the same inode number back [E6], and an mtime can be set back [E7].
- Do not keep an observer past one operation (a replay, one GC): within one the identity check makes reuse safe; across them it only saves a read nobody needs.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/segment.lua` content_hash returns the cached `{ size, sha }` without reading the segment when the file's size now equals the cached size.

**E2.** One `hashes` table is shared across loads in three places:
1. `lua/quickfix-review/store/journal.lua` replay passes one to every `checkpoint.load` it tries.
2. `lua/quickfix-review/store/checkpoint.lua` gc passes one to every load.
3. `lua/quickfix-review/store/maintenance.lua` gc fills one outside the lock and reuses it under the lock.

**E3.** `lua/quickfix-review/store/checkpoint.lua` load looks at its own segment three times by path: `uv.fs_stat` for the size, then an open in `log.at_line_start`, then one in `segment.read_fd` for the prefix.

### Lists

**E4.** `content_hash(` appears in three files: its definition and its two callers.
```sh
grep -rlF "content_hash(" lua | sort
```
```expect
lua/quickfix-review/store/checkpoint.lua
lua/quickfix-review/store/maintenance.lua
lua/quickfix-review/store/segment.lua
```

**E5.** `at_line_start(` appears in two files: its definition and its one caller.
```sh
grep -rlF "at_line_start(" lua | sort
```
```expect
lua/quickfix-review/log.lua
lua/quickfix-review/store/checkpoint.lua
```

### Outside

**E6.** git 2.56 on ext4: `git checkout` of an older version of a file can leave it with the same inode number and a later ctime. Checked 2026-11-14 in a fresh repo on this machine: commit `f`, commit a change to it, then `stat -c %i f`, `git checkout -q HEAD~1`, `stat -c %i f` gave the same number twice.

**E7.** coreutils touch (utimensat): setting a file's mtime back leaves its ctime at the time of the change.
```sh scratch-repo
touch -d 2000-01-01 a
test "$(stat -c %Y a)" -lt "$(stat -c %Z a)"
```
→ exit 0
