---
# quickfix-review-nvim-b14i
title: Copy every adopted snapshot through a temp
status: todo
type: bug
priority: normal
created_at: 2026-11-28T14:59:30Z
updated_at: 2026-11-28T21:19:59Z
parent: quickfix-review-nvim-r0oe
blocking:
    - quickfix-review-nvim-deq9
blocked_by:
    - quickfix-review-nvim-gbg3
---

## Review

**Symptom**: after a `qfr.lua adopt` into a project outside Git is killed mid snapshot copy, a comment's snapshot is reported corrupt and ignored, and the comment loses track of its lines more easily until you save the commented file.

**Decision: adopt writes each snapshot under a temporary name and gives it its real name only once it is complete, outside Git as in it.**
- If adopt is killed mid-copy, all that is left is a temporary file, never a half-copied snapshot.
- No corrupt-snapshot warning after a killed adopt.
- Adopt into a project outside Git only; nothing else changes.

| Situation | What you'll see |
|---|---|
| Adopt into a project outside Git is killed mid snapshot copy | No `snapshot <path> is corrupt` warning later; the leftover `<sha>.tmp.<pid>` is deleted a few seconds after a Neovim starts in that project, once it is over an hour old and its process is dead |
| Adopt completes | As today: every snapshot copied |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the snapshots a killed adopt never reached, not planned; the kill test of adopt, quickfix-review-nvim-deq9; copying only the snapshots comments name, quickfix-review-nvim-rl68.

**My choices, unconfirmed:** none.

**Root cause**: outside Git `copy_snapshots` writes each snapshot straight to its sha name [E1][E2][E9]; a kill mid-write leaves it short or empty [E3]. The journal is already in place, so no later adopt runs [E4]. Nothing deletes the snapshot [E7] and only a put of the same content rewrites it [E5]. Until a save re-anchors the comment [E10], it is relocated by search, not by a diff [E6].

**Reproduction**: in a project outside Git, adopt a review whose comment has a snapshot, kill Neovim mid-write of it, restart, edit and save the commented file → `snapshot <path> is corrupt (content does not match its hash); ignoring it`, once per session.

**Expected**: no warning; the comment is relocated by search, as when it has no snapshot, until you save the commented file.

## The edit

### Commit 1: Copy every adopted snapshot through a temp (quickfix-review-nvim-b14i)

`copy_snapshots` creates every snapshot with `segment.create_file` [E8], its temp named by `segment.tmp_for` with the in-repo `tmp_dir`, or none outside Git; the branch on `tmp_dir` and its own link go. `'exists'` counts as copied. The bytes are read from the source and written, never linked to it, with the source's mode. Its comment states that in every layout no partial file is left under a sha name. The segment copies into the staging dir keep `copy_file`, and the folder fsyncs after the copies stay.

## Verify

### Tests

- `scripts/test.sh test/test_storage_dir.lua` → exit 0
- `scripts/test.sh` → exit 0
- [ ] (commit 1) `qfr.lua adopt killed mid snapshot copy outside Git leaves no corrupt snapshot`: a plain project's old review holds a comment (so the adopted journal counts as a review) and one snapshot; `vim.uv.fs_write` is wrapped to write half of that snapshot's bytes and then raise; adopt → refuses or raises; every 64-hex-named file in the new snapshots dir hashes to its name; the test restores `fs_write`, then a second adopt is refused with `already has a review`.

### Manual

- Restore the direct write in `copy_snapshots` and run the new test → it fails on the hash check; put the fix back.

## Do not

- Do not match the wrapped `fs_write` on anything but the snapshot's bytes: the segment copies and the journal's own writes go through the same call. The raise leaves a half-written `<sha>.tmp.<pid>` behind, as a kill would; the hash check skips it only because its name is not 64 hex digits.

---

## Evidence

### Code

**E1.** `adopt.lua` `copy_snapshots` writes each missing snapshot straight to `<to>/<sha>` with `copy_file` when `tmp_dir` is nil, and copies to a temp then links it when given.

**E2.** `location.lua` `ensure_tmp` returns nil when `loc.in_repo` is false, which `resolve` leaves false for the default-directory review of a project outside Git, the only target adopt writes to.

**E3.** `adopt.lua` `copy_file` opens the target with `'wx'`, fills it in one `fs_write`, and removes it only when that returns short or the fsync fails, code a kill never reaches.

**E4.** `adopt.lua` `M.adopt` copies the snapshots after renaming the adopted journal into place, and `refusal` refuses a project whose journal is not empty.

**E5.** `snapshots.lua` `get` returns nil, warning once per path, for a file that does not end in `\n` or hash to its name; `put` rewrites the file at a sha only when that content is put again.

**E6.** `track.lua` `relocate`, the only caller of `snapshots.get`, falls back to `search` when it gets nil; `search` finds the anchor's lines only within 200 lines of the old line and calls a block of trivial lines with no telling context outdated, where the diff path does neither.

**E7.** `maintenance.lua` deletes no snapshot; `sweep_tmp`, run once a session 5 s after startup, removes from the snapshots dir only `<name>.tmp.<pid>` files of a dead pid older than an hour.

**E8.** `segment.lua` `create_file` writes the temp (default `<path>.tmp.<pid>`), fsyncs it, hard-links it to the path, never replacing it (`'exists'`), and unlinks the temp; `tmp_for` without `tmp_dir` gives `<path>.tmp.<pid>`.

**E10.** `buffer_sync.lua` on save gives a fresh snapshot and anchor to each comment whose position is not outdated and whose sha or lines differ from its anchor's.

### Lists

**E9.** `adopt.lua` holds the `copy_file` definition and calls for segments and both snapshot branches: `rg -c 'copy_file\(' lua/quickfix-review/store/adopt.lua` → prints `4`, after prints `2`
