---
# quickfix-review-nvim-rl68
title: Copy only the snapshots the adopted events name when adopting a review
status: todo
type: bug
priority: normal
created_at: 2026-11-19T21:27:15Z
updated_at: 2026-11-22T01:34:31Z
parent: quickfix-review-nvim-jto9
---

## Review

**Symptom**: `qfr.lua adopt` copies every snapshot in the old review, also ones no comment uses, whose file nobody can tell; adopted into a repo, they get committed.

**Decision: adopt copies only the snapshots the adopted comments, live or deleted, use.**
- Over-copying: an unused snapshot is left by an interrupted add, and GC deletes it [E3].
- Every adopt, into the repo or not.
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| the old review has a snapshot no adopted comment uses | it is not copied; adopt reports as today |

**Breaks or can't be undone:** nothing

**Not in this bean:** refusing to adopt a review with comments on files git ignores (quickfix-review-nvim-fm32).

**My choices, unconfirmed:** not copying unused snapshots, also when adopting into a review outside the repo.

**Root cause**: adopt copies every hex-named file in the old `snapshots/` that the new one lacks, whether or not an event names it [E1].

**Reproduction**:
1. In a review with one comment, plant a snapshot no event names, as the test "qfr.lua adopt after moving the project" does [E4].
2. Adopt it → the new `snapshots/` holds the planted snapshot.

**Expected**: the new `snapshots/` holds only snapshots the copied events name.

## The edit

### Commit 1: Copy only the snapshots the adopted events name

`copy_snapshots` in `lua/quickfix-review/store/adopt.lua` takes a set of names and copies only those.

- `M.adopt` builds the set with `segment.refs_of` [E2] over the bytes each staged segment was written with, before the staging dir is renamed into `loc.events`, so a later write to the target's `events/` cannot add names.
- The test that plants an unused snapshot and asserts it is copied now asserts it is not, and asserts its comment's own snapshot is copied [E4].

## Verify

### Tests

The storage-dir tests pass.
```sh
scripts/test.sh test/test_storage_dir.lua
```
→ exit 0

The whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) snapshots: an old review with one snapshot its comment's anchor names and one nothing names, adopted → only the first is in the new `snapshots/`.

### Manual

- [ ] (commit 1) Pass every name to `copy_snapshots` locally and run `scripts/test.sh test/test_storage_dir.lua` → the snapshots test fails; restore it. A temporary edit to the code under test.

### Code review

- The set comes from the staged bytes, before the rename.
- The other adopt tests pass unchanged.

## Do not

- Do not read `loc.events` after the rename to build the set: git or another writer can change it by then.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` `copy_snapshots` copies every file of kind `file` named by `^%x+$` that `to` lacks.

**E2.** `lua/quickfix-review/store/segment.lua` `refs_of` returns every 64-hex run in the lines after a segment's header; `lua/quickfix-review/store/maintenance.lua` builds `.refs` with it.

**E3.** `lua/quickfix-review/store/maintenance.lua` snapshot GC deletes only snapshots no event names, written whose event never landed, after a grace period.

### Lists

**E4.** `test/test_storage_dir.lua` has one adopt assertion that snapshots are copied.
```sh
grep -c "'snapshots copied'" test/test_storage_dir.lua
```
→ prints `1`
