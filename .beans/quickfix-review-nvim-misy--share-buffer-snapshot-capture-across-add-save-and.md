---
# quickfix-review-nvim-misy
title: Share buffer snapshot capture across add, save and re-anchor
status: todo
type: task
priority: normal
created_at: 2026-11-18T17:02:34Z
updated_at: 2026-11-21T14:35:52Z
parent: quickfix-review-nvim-jto9
---

## Review

**Decision: adding a comment, saving and `:ReviewReanchor` save the file's snapshot and warn exactly as today; this is a code cleanup and nothing you see changes.**

- Groundwork only: it lets quickfix-review-nvim-25nl skip the snapshot of a Git-ignored file on save and on `:ReviewReanchor` with a single change.
- The lines each comment points at, saving and the three warnings stay as they are.

| Situation | What you'll see |
|---|---|
| The snapshot is saved | Comments are added, re-anchored on save, or re-anchored by `:ReviewReanchor` as today. |
| It fails when adding | One `quickfix-review: snapshot not saved, the comment is anchored by its lines only: <err>` warning. The comment is added. |
| It fails on save | One `quickfix-review: snapshot not saved, comment anchors not updated: <err>` warning. No comment is re-anchored to the saved file. |
| It fails during `:ReviewReanchor` | One `quickfix-review: snapshot not saved, comments not re-anchored: <err>` warning, then `quickfix-review: no outdated comment on this line`, as today. The comment stays outdated. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** skipping the snapshot of a Git-ignored file (quickfix-review-nvim-25nl). The misleading `no outdated comment on this line` after a failed re-anchor snapshot: kept as today, not planned.

**My choices, unconfirmed:** none.

**Background.** `snapshots.put` is called in three places: `context.anchor` for add, `buffer_sync.write_back` for save and `navigate.reanchor` [E6]. Add warns inside `context.anchor` and keeps a lines-only anchor [E1][E4]; save and re-anchor read and store the buffer themselves, warn, and pass the result to `context.anchor` as `pre` [E2][E3].

## The edit

### Commit 1: Pin snapshot failures on save and re-anchor

Tests only, in `test/test_relocate.lua`, green against today's code. Model the `snapshots.put` stub on the add-path test [E5]. Copy that file's local `capture_notify` and `count_level` helpers into `test/test_relocate.lua` [E5]. Stub `put` after adding the comment and before the save or `:ReviewReanchor`, and check the info message as well as the warnings, so re-anchor's trailing message is pinned.

### Commit 2: Share buffer snapshot capture

`context.snapshot_buffer(bufnr)` is the one way to read a buffer and store its snapshot.

- **Returns** `snap, err`. `snap` is always `{ lines, sha }`; on a storage failure `sha` is nil and `err` is the storage error. It never warns.
- **Buffer**: nil or 0 means the current buffer; an invalid buffer gives empty lines, as `context.anchor` does now [E1].
- **`context.anchor(start_line, end_line, snap)`** takes the snapshot in place of `bufnr` and `pre`, and reads nothing itself. A nil `sha` gives a lines-only anchor. Its two test callers move to the new signature: `test/test_context.lua` passes its table as `snap`, and the `test/test_cli.lua` child passes `snapshot_buffer(0)` [E7].

Each caller keeps its own message and failure handling:
- add: captures, warns the add message on `err`, anchors with `snap` regardless.
- save: captures at the first current comment that moved; on `err` warns and leaves the loop, as now [E2].
- re-anchor: captures at the first outdated comment covering the cursor line; on `err` warns and re-anchors none of them [E3].

All three captures stay inside their `store.with_location` call [E2][E3][E4].

## Verify

### Tests

The affected tests pass.
```sh
scripts/test.sh test/test_comments.lua test/test_relocate.lua
```
→ exit 0

The whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Snapshot fails on save of a file with a comment shifted by an inserted line → the save warning once, no other warning, and the stored anchor unchanged.
- [ ] (commit 1) Snapshot fails on `:ReviewReanchor` over an outdated comment → the re-anchor warning then the `no outdated comment on this line` info, and the anchor and outdated state unchanged.
- [ ] (commit 2) Both tests above, the add-path failure test and the existing save and `:ReviewReanchor` tests pass unchanged.

### Manual

- Delete the `break` after the save warning in `write_back` and run the save failure test: it fails. Restore it.

### Code review

`context.lua` holds the only `snapshots.put` call under `lua/`.
```sh
grep -rn "snapshots\.put(" lua/
```
→ 1 lines

- No caller of `snapshot_buffer` warns twice or drops its own message; `snapshot_buffer` itself never calls `vim.notify`.

## Evidence

### Code

**E1.** `lua/quickfix-review/context.lua` `anchor` has two paths:
1. with `pre`, it copies `pre.lines` and `pre.sha` and reads nothing;
2. without `pre`, it resolves a nil or 0 buffer to the current one, reads its lines (`{}` for an invalid buffer), calls `snapshots.put`, and on failure warns the add message and leaves `sha` nil.

**E2.** `lua/quickfix-review/buffer_sync.lua` `write_back`, inside `store.with_location`:
1. relocates the tracked marks of the file's comments that have a snapshot;
2. for each comment it visits, notes whether it is outdated;
3. at the first current comment that moved, reads the buffer and calls `snapshots.put`;
4. on failure warns the save message and breaks, with no anchor collected yet and later comments unvisited;
5. otherwise anchors each such comment with `pre` and stores the changes, so `store.update` runs only when a change was collected.

**E3.** `lua/quickfix-review/navigate.lua` `reanchor` always uses the current buffer and, inside `store.with_location`:
1. at the first outdated comment covering the cursor line, reads the buffer and calls `snapshots.put`;
2. otherwise anchors each such comment with `context.anchor(..., pre)`; on failure warns the re-anchor message and sets `pre = false`, skipping every later anchor;
3. with no changes, notifies at INFO `quickfix-review: no outdated comment on this line` when a comment covers the line (always so after a failed snapshot), else `quickfix-review: no comment on this line`.

**E4.** `lua/quickfix-review/edit.lua` adds a comment inside `store.with_location`, calling `context.anchor(start_line, end_line, bufnr)` without `pre`.

**E5.** `test/test_comments.lua` "a snapshot that cannot be saved warns and still adds the comment" stubs `snapshots.put` to fail and uses the file-local `capture_notify` and `count_level`.

### Lists

**E6.** `snapshots.put` is called in exactly three places under `lua/`.
```sh
grep -rn "snapshots\.put(" lua/
```
→ 3 lines

**E7.** `test/test_cli.lua` and `test/test_context.lua` call `context.anchor` directly, once each.
```sh
grep -rnE "context('\))?\.anchor\(" test/
```
→ 2 lines
