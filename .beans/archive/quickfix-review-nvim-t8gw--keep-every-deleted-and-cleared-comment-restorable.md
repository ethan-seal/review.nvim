---
# quickfix-review-nvim-t8gw
title: Keep every deleted and cleared comment restorable
status: completed
type: task
priority: normal
created_at: 2026-11-20T17:27:36Z
updated_at: 2026-11-22T14:39:24Z
parent: quickfix-review-nvim-m7wa
blocked_by:
    - quickfix-review-nvim-njq9
---

## Review

**Decision: keep every deleted and cleared comment in the trash, with no limit.**
- Removes a limit: today only the last 1000 deleted or cleared comments stay restorable [E1].
- `:ReviewTrash` lists, and `:ReviewRestore {id}` restores, every comment ever deleted or cleared.
- A comment added through the Lua API, or written into the journal by hand, with the id of one you deleted is ignored, however long ago it was deleted [E2][E5].

| Situation | What you'll see |
|---|---|
| `:ReviewTrash` after more than 1000 deleted or cleared comments | Every one, newest first; none is missing |
| `:ReviewRestore {id}` of a comment deleted before the last 1000 deletions | The comment is back, as for any deleted one |

**Breaks or can't be undone:** A review with many deleted comments uses more memory while open in Neovim. The measured review state with 10k deletions used about 11 MB, compared with 1 MB under the cap [E6]. Listing and completing trash IDs walk the whole trash [E7]. Reusing an ID that the old cap would have discarded now leaves the comment in the trash [E2][E5].

The clear-by-ID command is tracked in quickfix-review-nvim-yz48.

**Decided (user, 2026-11-20).** `:ReviewTrash` has no cap. A 10k-item quickfix list opens in about 90 ms [E6]. Measure the same case in Telescope once quickfix-review-nvim-grjr lands.

**Background.** Today the reducer caps the trash after deletes, clears and checkpoint loads [E1]. The required predecessor quickfix-review-nvim-njq9 removes checkpoint reads and writes, including `load_state` and `STATE_VERSION`, and replays the full journal on load. Older checkpoints that already discarded removals are therefore bypassed without a version bump here. The original removal events remain in the journal [E4].

## The edit

### Commit 1: Keep every removal in the review's trash

The trash becomes the complete set of removed comments, including after a full replay.

- Delete `prune`, `M.TRASH_KEEP` and the remaining calls in `handlers.delete` and `handlers.clear` after quickfix-review-nvim-njq9 removes `M.load_state` [E1].
- Update the journal's bounded-trash and legacy-import sections and the `:ReviewTrash` help [E4]. Remove obsolete pruning language in the reducer header and `event_ids` documentation, the journal's ID-index comment, and legacy migration comments that still exist [E8].
- Tests: replace the `TRASH_KEEP` tests in `test/test_reduce.lua` with those under Verify; remove `TRASH_KEEP` from test fixtures and preserve coverage for an older removal when the source legacy file changes [E3].

## Verify

### Tests

| Check | Command |
|---|---|
| reducer | `scripts/test.sh test/test_reduce.lua` → exit 0 |
| suite | `scripts/test.sh` → exit 0 |

- [ ] (commit 1) 1500 adds then 1500 deletes: all 1500 in `trash` and `removed`, in removal order.
- [ ] (commit 1) An add of the first of those deleted ids → `duplicate`, the review unchanged.
- [ ] (commit 1) A restore of the first deleted id → live, and gone from `trash` and `removed`.
- [ ] (commit 1) Open a journal with 1500 individually logged deletions and a leftover checkpoint from a version that capped the trash. Restore the oldest ID from the replayed journal and confirm the leftover checkpoint file is untouched.

### Manual

- Add 1100 comments, `:ReviewClear!`, add one more and delete it: `:ReviewTrash` lists 1101 rows; `:ReviewRestore` the oldest by id.
- Negative check: put `prune` back with a bound of 1000; the 1500-delete test fails.

### Code review

- `rg -n 'prun|TRASH_KEEP' lua docs doc test` finds no references to capping or pruning the review trash.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/reduce.lua` `prune` keeps about the newest `M.TRASH_KEEP` (1000) entries of `state.removed` and drops the rest from `state.trash`; `handlers.delete`, `handlers.clear` and `M.load_state` call it.

**E2.** `lua/quickfix-review/reduce.lua` `add`, used by add and by each comment of an import, returns `duplicate` for an id in `state.trash` or live; the header's rules say an id pruned from the trash is applied.

**E3.** `test/test_storage_dir.lua` "a legacy comment deleted and then pruned from the trash is not re-imported" builds a clear of `TRASH_KEEP` comments so an older removal is pruned.

**E4.** `docs/journal.md` "Bounded trash" describes `TRASH_KEEP`, and the legacy-import bullet mentions a deletion pruned from the bounded trash; `doc/quickfix-review.txt` `:ReviewTrash` says the trash keeps the 1000 most recent removals.

**E5.** `store.lua` `add` passes the Lua API input to `record.normalize`, which preserves a supplied ID. `edit.lua` passes a fresh ID. `store/migrate.lua`'s imports start a new journal only when none exists, and the legacy re-import skips IDs already named by journal events.

**E7.** `store.lua` `trash` materializes all trashed comments for `init.lua`'s `complete_trash_ids`. `trash_list` walks every recorded removal and materializes each still-trashed comment.

**E8.** The reducer header and `event_ids` comment, the ID-index comment beside `reduce.event_ids` in `store/journal.lua`, and `store/migrate.lua`'s ID-index and legacy re-import comments describe pruning.

### Outside

**E6.** Measured 2026-11-20 with `nvim --clean -l`: replayed generated adds and clears through `reduce.apply`, with roughly 550-byte records and clears of 100. For 10k comments (11 MB journal), capped and uncapped replay took 96 ms and 52 ms, and held 1.1 MB and 10.9 MB of reduced state, respectively. A restore scanned the 10k removal list in 0.2 ms. Uncapped replay of 100k took 759 ms and held 108 MB. The separate 90 ms display measurement timed `setqflist` plus `copen` of 10k prebuilt rows.
