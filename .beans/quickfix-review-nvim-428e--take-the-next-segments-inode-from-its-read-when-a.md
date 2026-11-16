---
# quickfix-review-nvim-428e
title: Take the next segment's inode from its read when a sync moves on
status: scrapped
type: bug
priority: normal
created_at: 2026-11-15T02:01:47Z
updated_at: 2026-11-15T03:59:22Z
---

## Review

**Decision: when a sync moves on to the next segment, it records that segment's inode from the read itself, not from a stat taken before the read.**

| Situation | What you'll see |
|---|---|
| a sync moves on to a new segment while git removes and rewrites that segment (mid-checkout) | today: `attempt to index local 'nst' (a nil value)` from the sync. After: the sync reads it, or reports the existing gap ERROR when it is missing |
| a sync moves on while the new segment is replaced under a new inode | today: the next sync takes the replacement for a rewrite and reloads. After: the same, on the inode of the bytes actually read |
| nothing changes during the move-on | as today |

**Breaks or can't be undone:** nothing

**Not in this bean:** reloading when a sealed segment changes (quickfix-review-nvim-wuij, which relies on the inode coming from the read)

**My choices, unconfirmed:** none

**Symptom**: a sync can raise a Lua error when the next segment vanishes between its header read and its stat.

**Root cause**: `journal.read_tail` (`lua/quickfix-review/store/journal.lua`), in its move-on loop, reads the next segment's header, then `uv.fs_stat`s it into `nst`, then reads it with `log.read`, then sets `synced.ino = nst.ino`. `nst` is not checked: a file missing at the stat but present for the read (git unlinks and recreates it in between) indexes nil. When the stat succeeds on a file that is replaced before the read, `synced.ino` names a file whose bytes the state does not hold. `log.read` already returns the inode of the fd it read.

**Reproduction**: seal segment 1 from a simulated second Neovim (write `000002.jsonl` with its header and one add line), wrap `log.read_header` to rename `000002.jsonl` aside after it returns, and wrap `log.read` to rename it back before its call on that path; sync → `attempt to index local 'nst' (a nil value)`.

**Expected**: the sync reads segment 2 and `journal.position()` names it; `synced.ino` equals the inode `log.read` returned.

## Rests on

`lua/quickfix-review/store/journal.lua` read_tail stats the next segment into nst.
```sh
grep -cF "local nst = uv.fs_stat(next_path)" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` read_tail sets the inode from nst without a nil check.
```sh
grep -cF "n, next_path, nst.ino, res.offset, res.lines" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/log.lua` read returns the inode of the fd it read.
```sh
grep -cF "ino = stat and stat.ino" lua/quickfix-review/log.lua
```
→ prints `1`

## The edit

`lua/quickfix-review/store/journal.lua`, `M.read_tail`: remove the `nst` stat; the move-on sets `synced.ino` from `res.ino` of `read(next_path, 0, 0)`.

## Verify

### Tests

```sh
scripts/test.sh test/test_sealing.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] next segment gone at the stat: the Reproduction → no error, and the new comment is listed
- [ ] next segment replaced before its read: wrap `log.read` to rename a copy over `000002.jsonl` (new inode) before its call on that path → after the sync, `journal.position()` names segment 2 and the next sync does not reload

### Code review

`lua/quickfix-review/store/journal.lua` no longer stats the next segment before reading it.
```sh
grep -cF "nst" lua/quickfix-review/store/journal.lua
```
→ prints `0`


## Superseded

Replaced by quickfix-review-nvim-giyp: the reader takes the next segment's inode from the snapshot it parses, so this fix is part of that refactor.
