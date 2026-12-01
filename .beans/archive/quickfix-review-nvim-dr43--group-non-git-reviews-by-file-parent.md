---
# quickfix-review-nvim-dr43
title: Group non-Git reviews by file parent
status: completed
type: feature
priority: normal
created_at: 2026-11-29T23:32:02Z
updated_at: 2026-12-01T04:19:09Z
blocked_by:
    - quickfix-review-nvim-qjjh
---

## Review

**Decision: Keep reviews for files outside Git in Neovim’s data directory, grouped by parent folder.**
- The same file opens the same local review regardless of where Neovim starts.
- Files in the same folder share a review. A subfolder has its own review.
- Git reviews and storage overrides are unchanged. `qfr.lua` still uses the directory you run it from.

| Situation | What you'll see |
|---|---|
| Review a file outside Git, even from a Git working directory | Your comments and copies of the reviewed files go under Neovim’s data directory (usually `~/.local/share/nvim/review/` on Linux), in a directory named after the file’s parent folder with a short suffix. A symlink to that folder opens the same review. |

**Breaks or can't be undone:** Old comments stay where they were saved. `qfr.lua export` can read them from the original working directory if it still selects that journal.

**Not in this bean:** File-based Git routing (quickfix-review-nvim-qjjh); migrating old journals (not planned).

**My choices, unconfirmed:** Reuse the existing directory naming scheme.

**Background.** **How it works: [Where reviews are stored](../README.md#where-reviews-are-stored).** With default storage, adding from a Git working directory to a file outside Git is refused [E2].

## The edit

### Commit 1: Use the file’s parent for local review storage

The file-based scope chooses a local journal when the existing Git lookup classifies the file as outside a worktree. Use the canonical parent supplied by the scope dispatcher as the per-project root and input to `stdpath_dir` [E1]. Run the entire file action, including the eligibility check before the comment float opens, in that scope.

## Verify

### Tests

Focused tests: `scripts/test.sh test/test_storage_dir.lua` → exit 0

Whole suite: `scripts/test.sh` → exit 0

- [ ] (commit 1) Replace the outside-repo refusal case [E2]: add a comment on a plain file from a Git cwd → success; the hashed parent’s local journal and snapshot exist, and the Git review is unchanged.
- [ ] (commit 1) Add via a symlink to a parent folder, reopen by real path from a different cwd → the sign and comment are still present; CLI export from the real parent returns the comment. Two folders with the same basename keep separate reviews.

### Manual

- [ ] (commit 1) Temporarily key the non-Git review on cwd, then run the focused tests → the outside-repo add test fails. Restore the edit.

## Other steps

- [ ] (commit 1) Update the non-Git storage instructions in `./README.md` and `review.txt`.

---

## Evidence

### Code

**E1.** `location.lua` `stdpath_dir(root)` appends the root's basename and first 12 SHA-256 hex digits to `stdpath('data')/review/`; `stdpath_location` supplies a flat journal and snapshot layout for the result.

### Lists

**E2.** `test_storage_dir.lua` expects a refusal when adding outside the cwd's repo: `grep -cF 'a file outside the repo is refused before the float' test/test_storage_dir.lua` → prints `1`, after prints `0`
