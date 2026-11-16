---
# quickfix-review-nvim-tjhb
title: Skip a checkpoint past the segments a load listed, so the next sync does not crash
status: scrapped
type: bug
priority: normal
created_at: 2026-11-15T02:01:47Z
updated_at: 2026-11-15T03:59:22Z
---

## Review

**Decision: a load skips a checkpoint that stops in a segment created after the load listed the segments, and uses the next older one.**

| Situation | What you'll see |
|---|---|
| another Neovim seals a segment and checkpoints while this one is starting up | today: `bad argument #1 to 'fs_stat'` on the next sync, and the review never syncs again. After: the review loads, and the next sync reads the new segment |
| no seal during start-up | as today |

**Breaks or can't be undone:** nothing

**Not in this bean:** reloading when a sealed segment changes (quickfix-review-nvim-wuij, which relies on this skip)

**My choices, unconfirmed:** none

**Symptom**: a sync after such a load raises a Lua error from `read_tail` instead of syncing.

**Root cause**: `journal.replay` (`lua/quickfix-review/store/journal.lua`) lists the segments with `M.inspect`, then picks the newest checkpoint `checkpoint.load` accepts. `checkpoint.load` checks only that the checkpoint's segment exists on disk now, so it accepts one at segment N+1 that another Neovim created after `inspect` listed 1..N. The replay loop reads only listed segments at or past the checkpoint's, so it reads none and `out.path`, `out.ino`, `out.offset` stay nil. `load` copies them into `synced`, and the next `read_tail` calls `uv.fs_stat(nil)`.

**Reproduction**: with `segment_max_bytes = 1`, add comments until segment 3 exists and a checkpoint stops in it. Move `000003.jsonl` aside, restart with `checkpoint.list` wrapped to move it back before calling the original, then call `store.all()` (a sync) → Lua error `bad argument #1 to 'fs_stat'`.

**Expected**: the load uses the newest checkpoint at or below the last listed segment, and the sync reads segment 3.

## Rests on

`lua/quickfix-review/store/journal.lua` replay reads only the segments inspect listed.
```sh
grep -cF "for _, n in ipairs(j.segs) do" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/checkpoint.lua` load checks only that the checkpoint's segment is on disk now.
```sh
grep -cF "local st = uv.fs_stat(segment.path(j.events, doc.seg))" lua/quickfix-review/store/checkpoint.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` compares a checkpoint with the last listed segment nowhere but the sealed-hash line.
```sh
grep -c "j.segs\[#j.segs\]" lua/quickfix-review/store/journal.lua
```
→ prints `1`

`lua/quickfix-review/store/journal.lua` read_tail and seal_if_due each stat synced.path without checking it is set.
```sh
grep -cF "local st = uv.fs_stat(synced.path)" lua/quickfix-review/store/journal.lua
```
→ prints `2`

## The edit

`lua/quickfix-review/store/journal.lua`, `M.replay`: in the checkpoint loop, a loaded checkpoint whose `got.seg` is greater than `j.segs[#j.segs]` is skipped like a rejected one (the loop goes on to the next older checkpoint). Note the reason in a comment there: such a segment was never listed, so the replay would read nothing.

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

- [ ] checkpoint past the listed segments: the Reproduction → no error; `store.all()` lists every comment, including those in segment 3

## Do not

- Do not make `checkpoint.load` refuse such a checkpoint: it is valid, and a later load must still use it.


## Superseded

Replaced by quickfix-review-nvim-1cz5: replay starts the reader at the checkpoint's segment and finds later ones by reading, not from the listed segments.
