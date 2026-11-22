---
# quickfix-review-nvim-yz48
title: Clear only the listed comments with qfr.lua clear <id>...
status: completed
type: task
priority: normal
created_at: 2026-11-20T17:27:36Z
updated_at: 2026-11-22T18:54:50Z
---

## Review

**Decision: `qfr.lua clear <id>...` clears those comments together in one operation.**

| Situation | What you'll see |
|---|---|
| Every supplied ID is live | The listed comments move to the trash together and can be restored together. Exit 0. |
| An ID is unknown or already removed | `quickfix-review: not clearing: no live comment with id <id>, <id>` names every unavailable ID. The review is unchanged. Exit 1. |

Bare `qfr.lua clear` and `:ReviewClear` still clear the whole review. The review handoff adopts the new command in quickfix-review-nvim-lt2h.

**My choices, unconfirmed:** The error message wording.

## The edit

### Commit 1: Clear only the listed comments with qfr.lua clear <id>...

`clear` takes an optional list of ids naming the comments to remove.

- `cli.lua` `M.main`: `clear` with non-empty ids calls the new form; bare `clear` stays. Update `USAGE` and the header comment.
- `store.lua`: `M.clear(ids)`. Without `ids`, today's behaviour. With `ids`, one `mutate` that checks every id with `journal.get`, using journal IDs [E4]: all live, it logs one clear event holding them (duplicates once) [E1][E2]; else it logs nothing and returns those ids. A nil result still means refused [E3].
- `cli.lua`, testing for the id list first (it is truthy), writes the one error line naming every id that was not live and exits 1; it also exits 1 when the store refuses the change.
- `README.md` "Using a review from outside Neovim" and `doc/quickfix-review.txt` `*quickfix-review-qfr*`: add the `clear <id>...` line and a sentence.

## Verify

### Tests

| Check | Command |
|---|---|
| CLI | `scripts/test.sh test/test_cli.lua` → exit 0 |
| suite | `scripts/test.sh` → exit 0 |

- [ ] (commit 1) Three comments, `clear` of two ids → one clear event listing those two; export shows the third; exit 0.
- [ ] (commit 1) `clear` of one live id, one unknown id and one trashed id → no event logged, the live one still in the export; stderr's one line names the other two; exit 1.
- [ ] (commit 1) `clear` of only unknown ids → no event logged; exit 1.
- [ ] (commit 1) After `clear <id> <id>`, `:ReviewRestore` with no id (`store.last_removal`) names both.

### Manual

- Negative check: make the new form ignore its ids and clear everything; the first test fails.
---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` `M.clear`, inside `mutate` (which syncs under the lock before building), logs one clear event holding `journal.comments()`, the live records, or nothing for an empty review.

**E2.** `lua/quickfix-review/reduce.lua` `handlers.clear` trashes the reducer's own live record for each id the event lists, replies included, every removal of one clear sharing its eid, and `prune` keeps the newest event's removals; `store.lua` `M.last_removal` returns all ids of the last clear still in the trash; `init.lua` `restore_comment` with no id restores those, asking first when there is more than one.

**E3.** `lua/quickfix-review/store/sync.lua` `M.mutate_at` returns `build`'s result when it logs no events, and nil on every refusal (read-only review, lock or sync failure, failed write); `cli.lua` `clear` exits 1 on a falsy result.

**E4.** `lua/quickfix-review/store/record.lua` `normalize` keeps the record's `id`; `lua/quickfix-review/store/journal.lua` `get(id)` returns the live record with that id.
