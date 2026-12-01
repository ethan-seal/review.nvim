---
# quickfix-review-nvim-qjjh
title: Save review comments in the file’s repository
status: completed
type: feature
priority: normal
created_at: 2026-11-18T17:11:11Z
updated_at: 2026-12-01T03:45:24Z
---

## Review

**Symptom**: A comment I add from outside the repo disappears when I reopen the file from inside it.

**Decision: Store comments and snapshots in the file’s Git worktree, not the launch directory.**
- File actions and signs use the file’s own review, including with two repos open side by side.
- Whole-review commands, non-Git files, explicit storage settings and `qfr.lua` keep their current routing.

| Situation | What you'll see |
|---|---|
| File in a Git worktree | Comments and snapshots go in that worktree’s `.review/`. |
| Add on a Git-ignored file | `review: not adding a comment on <repo-relative path>: git ignores it, and its snapshot would be committed in .review/snapshots` [E3]. |
| Try a file action while Git cannot determine the worktree | `review: could not determine the review for <absolute path>; try again when Git responds`. No fallback journal is opened or changed. |

**Breaks or can't be undone:** Misfiled comments stay in their old journal. Read them with `qfr.lua export` from the original working directory if it still selects that journal.

**Not in this bean:** Non-Git storage (quickfix-review-nvim-dr43); whole-review commands (quickfix-review-nvim-phof); journal migration (not planned).

**My choices, unconfirmed:** Keep old comments in their existing journal; refuse to guess during a transient Git failure, with the warning above.

**Background.** **How it works: [Where reviews are stored](../README.md#where-reviews-are-stored).** `location.resolve` shares the documented directory-based lookup across Neovim and the CLI [E1][E6].

**Root cause**:
1. `add_comment` gets the file path; `location.resolve` uses global cwd instead [E1][E2].
2. The snapshot and event go to the launch directory’s review [E2].
3. Reopening from the repo selects its separate, empty review [E1].

**Reproduction**:
1. From an empty non-Git directory, open a committed file from a clean repo by absolute path. Add one `:ReviewAddIssue` comment.
2. Run `nvim --clean -l /path/to/review.nvim/scripts/qfr.lua export` from the repo → `[]`; from the launch directory → one comment.

**Expected**: Repo export → one comment; launch directory export → `[]`.

## The edit

### Commit 1: Route file review actions to their Git worktree

A review scope resolves a file to its journal and runs work in that store’s context [E1][E4].

- Use `utils.path_key` on the mapped file and take its parent; if the file is missing, resolve the parent instead, falling back to its normalized absolute path if absent [E7]. Use the same file identity for eligibility and Git context. Keep cwd on a classified Git miss; on a transient miss retry without guessing [E1][E7].
- Use the scope for file actions and signs. Buffer events use their event buffer [E2][E5]. Keep existing cwd routing for review-wide commands, headless calls and explicit settings [E1][E6].
- Follow **Capture** and **Isolation**. On a transient miss skip background work for that file and warn on an interactive file action. Do not change journal serialization or locking.

## Why it holds

**Property.** Each file operation stays in its selected review; each visible file draws from its own review.

```text
open comment editor in A → enter B in another split → save A's editor
edit event lands in A; B's journal and signs are unchanged
```

- **Capture:** Bind the review before prompting or deferring work. Eligibility checks, snapshot IO and writes must honor the bound location, including calls that currently resolve it directly. A callback never reselects it from the current window or cwd.
- **Isolation:** Key rendered state, position caches and redraws by journal; the cwd route and file route to the same journal must agree even in one session. Sync displayed reviews on focus or idle without pruning another review’s tracking state [E8].

## Verify

### Tests

Focused tests: `scripts/test.sh test/test_storage_dir.lua` → exit 0

Whole suite: `scripts/test.sh` → exit 0

- [ ] (commit 1) Two worktrees: add in A and B shown side by side with cwd in B → each has its own sign, event and snapshot; CLI export from each root contains only its comment. Change cwd and verify A keeps its sign; keep the existing picker assertion [E9].
- [ ] (commit 1) Deferred work: open A’s comment editor, enter B, then save the editor → only A records the edit. Fire a save event for a changed A file with B current → only A’s anchor and snapshot change.
- [ ] (commit 1) Git ignores the file: from outside that worktree, `:ReviewAddIssue` reports the table’s refusal and writes neither event nor snapshot.
- [ ] (commit 1) Transient Git failure: let the first lookup fail without a cached answer → the table’s warning, neither destination modified; retry after Git recovers → add goes into the worktree.

### Manual

- [ ] (commit 1) Temporarily force cwd routing and run the focused tests → the two-repo test fails. Restore the edit.

### Code review

- [ ] (commit 1) Check **Capture** at file action and event callbacks and **Isolation** at sync and tracker updates.

## Other steps

- [ ] (commit 1) Document Git file scope, which commands still use cwd, and old-review access in `./README.md` and `review.txt`. Record the property and rules by the scope dispatcher.

---

## Evidence

### Code

**E1.** `location.lua` `resolve` uses `getcwd(-1, -1)` for Git lookup; defaults to `<root>/.review` or `stdpath_dir(root)`. `storage_file` and `storage_dir` override default storage.

**E2.** `edit.lua` `add_comment` gets the buffer’s file via `get_real_filepath`, calls `store.commentable` before prompting, then calls `context.snapshot_lines` and `store.add` inside `store.with_location`.

**E3.** `location.lua` `committable` checks ignored files for in-repo locations; `why_not` and `refusal` form the warning.

**E4.** `state.lua` `new` and `Store:run` already provide independent store state and a scoped execution context.

**E5.** `lua/review/init.lua` `setup` syncs on global `DirChanged`, `FocusGained` and `CursorHold`, draws signs on buffer entry, and passes the event buffer to `buffer_sync` on reads and writes.

**E6.** `cli.lua` `main` dispatches `export` through the default store without calling plugin `setup`.

**E7.** `utils.lua` `path_key` returns a resolved absolute path when possible. `git_toplevel` distinguishes classified misses from transient failures, throttles retry, and walks up from a missing directory without caching that result.

**E8.** `view.lua` `render` skips nondefault stores; `signs.lua` `refresh_all` prunes tracking from a single comment list and draws signs in every loaded buffer.

### Lists

**E9.** `test_storage_dir.lua` expects the Git file’s sign to disappear on global `:cd`: `grep -cF 'sign gone after :cd to delta' test/test_storage_dir.lua` → prints `1`, after prints `0`
