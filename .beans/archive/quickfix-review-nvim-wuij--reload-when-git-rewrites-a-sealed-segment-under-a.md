---
# quickfix-review-nvim-wuij
title: Reload when git rewrites a sealed segment under a running Neovim
status: completed
type: bug
priority: normal
created_at: 2026-11-08T04:47:01Z
updated_at: 2026-11-18T03:25:59Z
parent: quickfix-review-nvim-xeal
blocked_by:
    - quickfix-review-nvim-koex
    - quickfix-review-nvim-et1c
---

## Review

**Symptom**: after git rewrites an older review file, a running Neovim shows the old review until restarted, contrary to `README.md` [E1].

**Decision: on every sync, reload the review when an older review file's stat differs from the one it was read under.**
- Stale-cache detection by file stat, not by hashing or a git hook.
- The next sync shows the new review, with no message.
- No reload when another Neovim starts a new file or nothing changed.

| Situation | What you'll see |
|---|---|
| `git merge`, `checkout`, `reset`, `stash pop` or an in-place edit rewrites an older review file while Neovim runs | the next sync [E5] shows the new review |
| after such a rewrite, your comment starts a new file | no warning; the next sync shows the new review |
| an older file is replaced by an identical copy, or only its metadata changes | one silent reload; the same comments, no duplicates |
| a sync lands mid-checkout, while an older file is missing | `<file> is missing (the journal has a gap); the review will not be modified until the file is fixed`, cleared by the next sync |

**Breaks or can't be undone:** nothing.

**Not in this bean:** applying a changed file without a full reload (not planned). Built on the stat recorded with each sealed segment's checked read (quickfix-review-nvim-giyp, quickfix-review-nvim-et1c) and on `rewrite_before` (quickfix-review-nvim-koex).

**My choices, unconfirmed:** a silent reload; no retry of a mid-checkout sync; no warning from a stale seal.

**Root cause**: a sync checks only the segment it is reading, never one it has moved past [E2], so a change to a sealed segment causes no reload.

**Reproduction**: with `segment_max_bytes = 1`, add one comment (sealing segment 1). Rename over `events/000001.jsonl` a file with one more add event → `store.all()` lists one comment, not two.

**Expected**: two: the reload rejects the now-mismatched checkpoint [E3].

## The edit

### Commit 1: Reload when a sealed segment's stat identity changed

`lua/quickfix-review/store/reader.lua`, `reader.read`: a guard at the top of every call that compares each sealed segment's stat identity on disk with the one the reader recorded for it. A sealed segment is one below the reader's; a stat identity is what `file.stat_id` returns (device, inode, size, mtime, ctime).

- Any difference is `'stale'`; a missing file differs.
- It runs once per call, before the first step reads anything (Rule B), and costs one `fs_stat` per sealed segment.
- It assigns nothing and sinks nothing (Rule C).
- It lives in `reader.read`, not in `read_tail`, whose early stale return comes first [E4].

### Commit 2: Seal without a warning when the read after it is stale

`lua/quickfix-review/store/journal.lua`, `seal_if_due`: a stale answer from the read after the new segment was created returns false with no warning, since the next sync reloads (Rule C). A failed read, or one that did not reach the new segment, still warns.

## Why it holds

**Property:** after a sealed segment is rewritten, the next sync reloads. It assumes a local filesystem where a rewrite changes the size, the inode number or the ctime [E6, E7].

```
load    the checkpoint's verification reads seg 1 whole on one fd (identity S1)
sync 2  seg 1 still has S1; the reader moves on from seg 2, read whole on one fd (S2)
        ... git checkout writes a new seg 1, reusing the inode number ...
sync 3  seg 1's identity ≠ S1 (its ctime) → stale, nothing assigned; reload
```

- **Rule A, the identity is of the bytes checked.** Each sealed segment's recorded identity is the fstat of the read whose bytes were checked against the review, taken before any byte was read. A change before that read fails its check; a change after it changes the identity. Covers the load and sync 2.
- **Rule B, compare first.** The guard runs before the first step of every `reader.read`, and every sync that does not reload outright runs one [E4]. Covers sync 3; a change during a sync is seen by the next.
- **Rule C, a stale answer changes nothing.** Neither the guard nor a stale step assigns anything, so after a failed reload or a stale seal the next sync compares again.

**Not covered:** a rewrite that leaves every stat field equal: same size, within one timestamp tick, or on a filesystem without a real change time.

## Verify

### Tests

The sealed-segment reload tests.
```sh
scripts/test.sh test/test_storage_dir.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

In `test/test_storage_dir.lua`, with the union-merge tests; another Neovim is simulated by writing segment bytes directly, as `test/test_persistence.lua` does.

- [ ] (commit 1) git rewrites a sealed segment: the Reproduction, the new file holding the old bytes plus the new event → `store.all()` lists both comments with no restart, and no WARN or ERROR is notified
- [ ] (commit 1) edited in place: wait 20 ms, change one letter of a comment in `000001.jsonl` through the same inode (same size), then restore its atime and mtime, so only its ctime differs → the next sync shows the changed text
- [ ] (commit 1) rewritten just after the read that recorded the identity, with `rewrite_before` on `file.read`: at start-up from a checkpoint in segment 2, right after the load's read of segment 1; and in a running Neovim, right after the move-on's read of it → in both, the next sync shows the changed text
- [ ] (commit 1) mid-checkout, then an identical copy: remove `000001.jsonl`, sync → the gap ERROR; put back a byte-identical copy (a new inode), sync → one reload, the same comments with no duplicate, and no ERROR
- [ ] (commit 1) no needless reload: wrap `journal.replay`; sync 3 times with nothing changed, then have another Neovim seal two segments between two syncs → 0 calls, and the new comments are listed
- [ ] (commit 2) sealing after a rewrite: with `segment_max_bytes` lowered so the next comment seals segment 2, rewrite segment 1, then add a comment → no WARN, and the next sync shows segment 1's new text

### Manual

- [ ] Remove the guard from `reader.read`, run `scripts/test.sh test/test_storage_dir.lua` → the first three tests fail; restore it. Not a test: it needs a temporary edit to the code under test.

### Code review

`lua/quickfix-review/store/reader.lua` compares stat identities.
```sh
grep -F "file.stat_id(" lua/quickfix-review/store/reader.lua
```
→ 1+ lines

- Each rule in Why it holds holds in the finished code: the guard is above the first step's first read, and every recorded identity comes from the fd its bytes were checked through.

## Other steps

- [ ] (commit 1) The guard's comment states the property and Rules A to C.
- [ ] (commit 1) `docs/journal.md`: in the paragraph that says "Sealed segment N changes on such a merge", add that a running Neovim compares each sealed segment's stat identity on every sync and reloads when one changed.

## Do not

- Do not compare fewer fields than the stat identity holds, nor leave ctime out (breaks Rule A): git can reuse the inode number [E6], and tools can restore an mtime [E7].
- Do not run the guard after a step's read (breaks Rule B): lines read under a changed sealed segment would be applied before the reload.
- Do not re-hash sealed segments on every sync: a sync runs on focus, `CursorHold` and `BufEnter` [E5].

---

## Evidence

### Code

**E1.** `README.md` says that after `git checkout` or `git switch` a running Neovim picks up the review on its next sync.

**E2.** `lua/quickfix-review/store/journal.lua` read_tail checks, of the segments it has read, only the one at `synced.seg` (its inode, that its size is not below `synced.offset`, and the last `TAIL_BYTES` before it), and neither reads nor stats a segment below `synced.seg`.

**E3.** `lua/quickfix-review/store/checkpoint.lua` load rejects a checkpoint whose recorded size or sha of a sealed segment differs from the file's.

**E4.** `lua/quickfix-review/store/sync.lua` sync_data calls `journal.read_tail` on every sync except a full one, which reloads outright; `read_tail` returns stale straight away when the sync switched review or the review is not loaded as a v3 journal; when it returns stale, sync_data calls `migrate.open`, which loads a review that has segments through `journal.load`.

### Lists

**E5.** `lua/quickfix-review/init.lua` syncs on FocusGained, CursorHold and BufEnter.
```sh
grep -oE "nvim_create_autocmd\('(FocusGained|CursorHold|BufEnter)'" lua/quickfix-review/init.lua
```
```expect
nvim_create_autocmd('FocusGained'
nvim_create_autocmd('CursorHold'
nvim_create_autocmd('BufEnter'
```

### Outside

**E6.** git 2.56 on ext4: `git checkout` of an older version of a file can leave it with the same inode number and a new ctime. Checked 2026-11-14 in a fresh repo on this machine: `stat -c '%i %Z' f` before and after `git checkout -q HEAD~1`, one second apart, printed inode `26085841` both times and ctimes `1794711249` then `1794711250`.

**E7.** coreutils touch (utimensat): setting a file's mtime leaves its ctime at the time of the change.
```sh scratch-repo
touch -d 2000-01-01 a
test "$(stat -c %Y a)" -lt "$(stat -c %Z a)"
```
→ exit 0
