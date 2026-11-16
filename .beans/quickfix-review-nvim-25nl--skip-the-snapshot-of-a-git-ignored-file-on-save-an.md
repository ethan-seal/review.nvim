---
# quickfix-review-nvim-25nl
title: Share the buffer snapshot step and skip it for git-ignored files on save and :ReviewReanchor
status: draft
type: feature
priority: normal
created_at: 2026-11-14T19:01:32Z
updated_at: 2026-11-14T19:01:47Z
blocked_by:
    - quickfix-review-nvim-tsfm
---

## Review

**Decision: a review stored in the repo writes no snapshot on save or `:ReviewReanchor` for a file git ignores or that is outside the repo.**
- A secret leaking into version control: a comment that reached such a file earlier (adopted, or made by an older version) gets a fresh full copy of it in the tracked `.quickfix-review/snapshots/` on every save that moved it [E1].
- Comments already on such a file stay and keep their stored anchor; only the snapshot stops being refreshed. When git cannot answer, the file is treated the same way.
- A snapshot that cannot be saved warns once and behaves as today on add, save and `:ReviewReanchor`.
- Nothing else changes: saving or re-anchoring any other file, and reviews stored outside the repo.

| Situation | What you'll see |
|---|---|
| save such a file when it has a comment | no snapshot is written, no warning, and its comments keep their stored anchor |
| `:ReviewReanchor` in such a file | a warning, `quickfix-review: not re-anchoring <rel path>: git ignores it, and its snapshot would be committed in .quickfix-review/snapshots`; nothing is re-anchored and no snapshot is written |

**Breaks or can't be undone:** nothing

**Not in this bean:** refusing new comments on such files, and `location.committable(file)`, the check this bean calls (quickfix-review-nvim-tsfm).

**My choices, unconfirmed:** the skip is silent on save; the `:ReviewReanchor` message, whose text after `<rel path>: ` is the same as in tsfm's refusal for each of its three cases (ignored, outside the repo, git could not check).

**Background.** Three places read a buffer's lines, store them as a snapshot and warn when that fails: `write_back`, the save handler in `lua/quickfix-review/buffer_sync.lua` [E1], `reanchor` in `lua/quickfix-review/navigate.lua` [E2], and `anchor` in `lua/quickfix-review/context.lua` [E3], and no other [E4]. Each has its own warning [E5] and its own way to carry on. Only the add path's failure is tested [E6][E7].

## The edit

### Commit 1: Pin the warning when a save or :ReviewReanchor cannot snapshot

Tests only, in `test/test_relocate.lua` beside the save tests, each stubbing `snapshots.put` to fail as `test/test_comments.lua` does [E8] and restoring it. They pass before and after commit 2.

### Commit 2: Extract the buffer snapshot step into context.snapshot_buffer

`snapshot_buffer(bufnr, consequence)` in `lua/quickfix-review/context.lua` is the one step that turns a buffer into a stored snapshot, and the one place that warns when it cannot.

- **Interface**: returns the buffer's lines and the snapshot's sha; on failure the lines and nil, after one warning `quickfix-review: snapshot not saved, <consequence>: <err>`. `bufnr` 0 or nil is the current buffer, and an invalid buffer has no lines, as in `anchor` today [E3].
- Each caller keeps what it does with a nil sha:
  - `context.anchor` without `pre`, consequence `the comment is anchored by its lines only`: the anchor has no sha [E3].
  - `write_back`, consequence `comment anchors not updated`: no further anchor is updated [E1].
  - `navigate.reanchor`, consequence `comments not re-anchored`: nothing is re-anchored [E2].
- Behaviour-preserving: no test changes.

### Commit 3: Skip the snapshot of a git-ignored file on save and :ReviewReanchor

`write_back` and `navigate.reanchor` ask `location.committable(file)` once per call, before their comment loop. On a refusal neither calls `snapshot_buffer` nor updates any anchor of that file; `reanchor` warns with the table's message and returns.

## Verify

### Tests

The relocation, comment and sync tests pass.
```sh
scripts/test.sh test/test_relocate.lua test/test_comments.lua test/test_sync.lua
```
→ exit 0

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

Commit 3's tests go in `test/test_storage_dir.lua`, with repos built by its `git_in`. Their comment on `.env` is planted in the journal, since the editor refuses it.

- [ ] (commit 1) save with a failing snapshot: a comment below an inserted line, the file saved → exactly one warning `quickfix-review: snapshot not saved, comment anchors not updated: <err>`, and the stored anchor is unchanged.
- [ ] (commit 1) reanchor with a failing snapshot: an outdated comment, `:ReviewReanchor` on its line → exactly one warning `quickfix-review: snapshot not saved, comments not re-anchored: <err>`, and the comment is still outdated.
- [ ] (commit 3) save skips the snapshot: `.env` ignored with a planted comment, a line inserted above it, `.env` saved → no new file in `.quickfix-review/snapshots/`, no `update` event, no warning, and the stored anchor unchanged.
- [ ] (commit 3) reanchor skips the snapshot: the same comment made outdated, `:ReviewReanchor` on it → the table's warning, no new snapshot and no `update` event.
- [ ] (commit 3) git fails: `git check-ignore` stubbed to exit 128, a commented tracked file edited and saved → no new snapshot and no `update` event.

### Manual

- [ ] Before commit 2, delete the warning in `write_back` locally and run `scripts/test.sh test/test_relocate.lua` → the commit 1 save test fails; restore it. Not a test because it needs a temporary edit to the code under test.
- [ ] Drop the `committable` check in `write_back` locally and run `scripts/test.sh test/test_storage_dir.lua` → the save-skips test fails; restore it. Same reason.

### Code review

After commit 2, `lua/quickfix-review/context.lua` is the only file that calls snapshots.put.
```sh
grep -rlF "snapshots.put(" lua/quickfix-review
```
→ prints `lua/quickfix-review/context.lua`

- No save or re-anchor reaches `snapshots.put` for an in-repo review without `committable` having said yes for that file in the same call.
- The existing save and `:ReviewReanchor` tests in `test/test_relocate.lua`, the add-path test in `test/test_comments.lua` and the commit 1 tests pass unchanged after commits 2 and 3.

## Do not

- Do not cache the answer per buffer. A `.gitignore` edit has to take effect on the next save.
- Do not delete the comment's old snapshot. GC removes it once nothing references it, and until then it is what the comment is located by.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/buffer_sync.lua` `write_back`, for the comments of the saved file, in order:
1. at the first comment that moved, reads the buffer's lines and calls `snapshots.put`;
2. on failure warns `quickfix-review: snapshot not saved, comment anchors not updated: <err>` and leaves the loop;
3. otherwise anchors each moved comment to those lines and that sha.

**E2.** `lua/quickfix-review/navigate.lua` `reanchor`, for the comments covering the cursor line, in order:
1. at the first outdated one, reads the buffer's lines and calls `snapshots.put`;
2. on failure warns `quickfix-review: snapshot not saved, comments not re-anchored: <err>` and re-anchors none;
3. otherwise anchors each outdated one to those lines and that sha.

**E3.** `lua/quickfix-review/context.lua` `anchor`, given no `pre`: takes `bufnr` 0 or nil as the current buffer and an invalid buffer as no lines, calls `snapshots.put`, and on failure warns `quickfix-review: snapshot not saved, the comment is anchored by its lines only: <err>` and returns an anchor with no sha.

### Lists

**E4.** Three files under lua/quickfix-review call snapshots.put.
```sh
grep -rlF "snapshots.put(" lua/quickfix-review | sort
```
```expect
lua/quickfix-review/buffer_sync.lua
lua/quickfix-review/context.lua
lua/quickfix-review/navigate.lua
```

**E5.** Three warnings under lua/quickfix-review start with "snapshot not saved, ".
```sh
grep -rhoF "'quickfix-review: snapshot not saved, " lua/quickfix-review | wc -l
```
→ prints `3`

**E6.** No file under test/ names the save or the reanchor warning.
```sh
grep -rlE "anchors not updated|comments not re-anchored" test
```
→ 0 lines

**E7.** `test/test_comments.lua` has one test of the add path's warning.
```sh
grep -cF "a snapshot that cannot be saved warns and still adds the comment" test/test_comments.lua
```
→ prints `1`

**E8.** `test/test_comments.lua` stubs snapshots.put to fail in one place.
```sh
grep -cF "snapshots.put = function() return nil, 'Could not write snapshot' end" test/test_comments.lua
```
→ prints `1`
