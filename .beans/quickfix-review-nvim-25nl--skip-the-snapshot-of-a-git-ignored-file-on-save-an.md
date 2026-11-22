---
# quickfix-review-nvim-25nl
title: Skip snapshots of Git-ignored files on save and re-anchor
status: todo
type: feature
priority: normal
created_at: 2026-11-14T19:01:32Z
updated_at: 2026-11-21T14:35:34Z
parent: quickfix-review-nvim-jto9
blocked_by:
    - quickfix-review-nvim-tsfm
    - quickfix-review-nvim-misy
---

## Review

**Decision: in a review stored in the repo, save and `:ReviewReanchor` copy no file that git ignores or that lies outside the repo into `.quickfix-review/snapshots/`.**
- A secret leaking into version control: while such a file has a comment that is not outdated (from `qfr.lua adopt` or an older version), each save that changes it copies it into the tracked `.quickfix-review/snapshots/` [E1][E3].
- Comments already on such a file stay; the line each is saved at is not updated, and its earlier copy still places it. Git failing or timing out counts as ignored.
- Nothing else changes: saving or re-anchoring any other file, and reviews stored outside the repo.

| Situation | What you'll see |
|---|---|
| save such a file when it has a comment | no copy is written, no warning, and the line each comment is saved at is unchanged |
| `:ReviewReanchor` on an outdated comment in such a file | a warning, `quickfix-review: not re-anchoring <rel path>: git ignores it, and its snapshot would be committed in .quickfix-review/snapshots`; nothing is re-anchored and no copy is written |

**Breaks or can't be undone:** nothing

**Not in this bean:** refusing new comments on such files, and `location.committable(file)`, the check this bean calls (quickfix-review-nvim-tsfm). `context.snapshot_buffer`, the shared snapshot step (quickfix-review-nvim-misy). Adopt checks copied comments in quickfix-review-nvim-fm32 and skips unused snapshots in quickfix-review-nvim-rl68.

**My choices, unconfirmed:** the skip is silent on save; git is asked only when a copy would be written, so `:ReviewReanchor` with no outdated comment on the line says so as today; the `:ReviewReanchor` message, which ends as tsfm's refusal does for each of its three cases.

**Background.** Save is `write_back` in `lua/quickfix-review/buffer_sync.lua`, re-anchor is `reanchor` in `lua/quickfix-review/navigate.lua`; each snapshots the buffer at most once per call [E1][E2], after misy with `context.snapshot_buffer(bufnr)`, which returns `snap, err` and never warns.

## The edit

### Commit 1: Build the not-committable reason in one place

One function beside `location.committable` turns a file and its case into the text after the verb, `<rel path>: <reason>` (ignored, outside the repo, git could not check), and tsfm's two refusals use it. No message changes.

### Commit 2: Skip the snapshot of a Git-ignored file on save and :ReviewReanchor

`write_back` and `navigate.reanchor` ask `location.committable(file)` where they would call `context.snapshot_buffer`, so at most once per call and only when a copy would be written; git then never runs on a save that writes none. The question is inside their `store.with_location` call, so the answer is for the location the snapshot would be written to: `committable` asks about `location.resolve()`'s review (tsfm), as the snapshot does [E3]. On a refusal neither calls `context.snapshot_buffer` nor updates any anchor of that file. `write_back` leaves its loop and takes its no-update path as today [E1]; `reanchor` warns `quickfix-review: not re-anchoring ` followed by commit 1's text, and returns without its `no outdated comment on this line` info [E2].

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

Commit 2's tests go in `test/test_storage_dir.lua`, with repos built by its `git_in`. Their comment on `.env` is planted in the journal, since the editor refuses it.

- [ ] (commit 1) tsfm's refusal tests in `test/test_storage_dir.lua` and `test/test_comments.lua` pass without edits.
- [ ] (commit 2) save skips the snapshot: `.env` ignored with a planted comment, a line inserted above it, `.env` saved → no new file in `.quickfix-review/snapshots/`, no `update` event, no warning, and the stored anchor unchanged.
- [ ] (commit 2) reanchor skips the snapshot: the same comment made outdated, `:ReviewReanchor` on it → only the table's warning, no new snapshot and no `update` event.
- [ ] (commit 2) git fails: `committable`'s `check-ignore` call stubbed to fail as `with_failing_git` stubs `rev-parse`, with `rev-parse` left working so the review stays in the repo, a commented tracked file edited and saved → no new snapshot and no `update` event.

### Manual

- [ ] Drop the `committable` check in `write_back` locally and run `scripts/test.sh test/test_storage_dir.lua` → the save-skips test fails; restore it.

### Code review

- No save or re-anchor reaches `context.snapshot_buffer` for an in-repo review without `committable` having said yes for that file in the same `store.with_location` call.
- The existing tests in `test/test_relocate.lua` and `test/test_comments.lua`, misy's save and re-anchor snapshot failure tests among them, pass without edits.

## Do not

- Do not cache the answer per buffer. A `.gitignore` edit has to take effect on the next save.
- Do not delete the comment's old snapshot. GC removes it once nothing references it, and until then it is what the comment is located by.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/buffer_sync.lua` `write_back`, inside one `store.with_location` call, for the comments of the saved file, in order:
1. relocates the marks of those with a snapshot;
2. at the first comment that is not outdated and moved (its range, or the file's content, differs from its anchor's), snapshots the buffer's lines once;
3. on failure warns and leaves the loop;
4. otherwise anchors each moved comment that is not outdated to that snapshot.

**E2.** `lua/quickfix-review/navigate.lua` `reanchor`, inside one `store.with_location` call, for the comments covering the cursor line, in order:
1. at the first outdated one, snapshots the current buffer's lines once;
2. on failure warns and re-anchors none;
3. otherwise anchors each outdated one to that snapshot;
4. with no change, notifies `quickfix-review: no outdated comment on this line` (or `no comment on this line`) and returns.

**E3.** Where a snapshot goes:
1. `lua/quickfix-review/snapshots.lua` `put` writes into `location.resolve().snapshots`;
2. `lua/quickfix-review/store/location.lua` `resolve` returns the pinned location while a `with_location` call runs;
3. for a review in the repo, `repo_location` in that file puts `snapshots` at `<root>/.quickfix-review/snapshots`, outside the self-ignoring `local/`, and the file's header comment calls `snapshots/` tracked.
