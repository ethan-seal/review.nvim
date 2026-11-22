---
# quickfix-review-nvim-lt2h
title: Clear only exported comments in the review handoff
status: draft
type: task
priority: normal
created_at: 2026-11-21T14:32:26Z
updated_at: 2026-11-21T14:39:33Z
blocked_by:
    - quickfix-review-nvim-yz48
    - quickfix-review-nvim-jdu0
---

## Review

**Symptom** A comment added after `rv-done.sh` writes its JSON export can be cleared without appearing in that file [E1][E3].

**Decision: finishing a review clears only the comments in its final JSON export.**

| Situation | What you'll see |
|---|---|
| A comment is added after the JSON export | It stays in the review. |
| An exported comment is deleted before clear | `rv-done.sh` exits before moving the files to `.reviews/done/` and clears none of the remaining exported comments. |
| The review is empty | The files move to `.reviews/done/` without clearing the review. |
| A comment gains a reply after export | The comment goes to the trash with its new reply [E2]. |

Exporting comments without a location comes from quickfix-review-nvim-jdu0. Clearing only when every listed comment is still open comes from quickfix-review-nvim-yz48. The earlier Markdown export used for review is outside this cutover.

## The edit

### Commit 1: Clear only the IDs from the successful export

- In `~/.claude/commands/rv-done.sh`, parse the completed `${BASENAME}.json` array and pass each ID as a separate argument to `qfr.lua clear`. Preserve whitespace in IDs and propagate parse or argument errors before clear. Skip clear for an empty array and stop before moving files if clear fails.

- In `~/.claude/commands/rv-check.md`, change "clear the review (all comments in this project)" to "clear the comments it exported".


## Verify

### Manual

- In a project with a review, add a comment after the JSON export and verify it stays. Run again, deleting an exported comment after the JSON export, and verify nothing is cleared and archiving stops.
- Run with an empty review and verify that the script archives without calling clear. Feed it invalid JSON and verify it stops before clear or archive.
- Temporarily use bare `clear` on a non-empty export and repeat the first manual check. It should catch the extra removal.

## Do not

- Passing zero IDs invokes bare `clear`. Skip the command for an empty export.
- Finish ID extraction and check its result before calling clear. A failed extraction inside shell process substitution can be missed by `set -e`.

---

## Evidence

### Code

**E1.** `~/.claude/commands/rv-done.sh` has `set -euo pipefail` and exports to `${BASENAME}.json` in one `qfr.lua` process and clears in another.

**E2.** `lua/quickfix-review/reduce.lua` `handlers.clear` trashes the reducer's current record for each listed ID.

**E3.** `lua/quickfix-review/store.lua` `M.clear` gets all live records under `mutate` when invoked without IDs.
