---
# quickfix-review-nvim-zimx
title: Link fix commits to comments with Review-Comment trailers
status: completed
type: epic
priority: normal
created_at: 2026-11-16T22:29:01Z
updated_at: 2026-11-17T16:43:59Z
---

## Review

**Decision: a fix commit names the comments it answers in `Review-Comment:` trailers, and the editor and the CLI find a comment's fix commits by reading them.**
- Nothing is stored on the comment: the link lives in git history, so an amend or rebase keeps it.
- In the editor, `:ReviewFix` opens a comment's fix commit; outside it, `qfr.lua fixes <id>` lists them as JSON.
- The documented agent workflow gains one step: commit the fix with the trailer, then reply `Done: …`.

**Breaks or can't be undone:** nothing

**Background.** Today nothing links a comment to the commit that fixed it. The arc first moves the git runner out of `lua/quickfix-review/context.lua` into `utils.git` and adds the lookup, `lua/quickfix-review/fixes.lua`; then the two callers show it.

## Shared data

Stated here once; quickfix-review-nvim-k62w implements it, and the other subtasks document and call it.

- **The trailer:** one `Review-Comment: <id>` line per comment the commit answers, in the message's last paragraph, which is what `git commit --trailer 'Review-Comment: <id>'` writes. The reader also accepts several ids on one line, separated by commas and/or whitespace, and the key in any letter case.
- **The lookup:** `fixes.commits(id, opts)` → the commits reachable from `HEAD` whose trailers name `id` exactly, newest first, each `{ sha, subject, ids }`; or `nil, 'git log failed'`. A mention of the id in the subject or body, or a longer id starting with it, does not count.
- **The failure message**, shown by both callers: `quickfix-review: could not look up fixes: git log failed`.

## Subtasks

In dependency order.

| Bean | What | Files touched | Workable today |
|---|---|---|---|
| quickfix-review-nvim-k62w | move the git runner into `utils.git`; find fix commits by trailer (2 commits, no visible change) | `context.lua`, `utils.lua`, `fixes.lua` | yes |
| quickfix-review-nvim-b841 | `:ReviewFix` opens a comment's fix commit in a scratch buffer | `plugin/quickfix-review.lua`, `init.lua`, `config.lua`, `edit.lua`, help | after k62w and quickfix-review-nvim-1p5m |
| quickfix-review-nvim-2vm3 | `qfr.lua fixes <id>`; the trailer and the commit step in the agent workflow docs | `cli.lua`, README, help | after k62w and quickfix-review-nvim-45i7 |

quickfix-review-nvim-1p5m (the cursor-line comment picker) and quickfix-review-nvim-45i7 (the help's `qfr.lua` section and the rest of the agent workflow) are in epic quickfix-review-nvim-fvlq.

## Shared hazards

- Do not store a sha on the comment: a rebase or amend would leave it pointing at a commit that no longer exists.
- `--grep` only narrows the walk; a commit is a fix only when the parsed trailer ids contain the id.

## Acceptance

- [ ] An agent following the README commits a fix with a `Review-Comment:` trailer and replies `Done: …`.
- [ ] `:ReviewFix` on that comment opens the commit; `qfr.lua fixes <id>` lists it.
- [ ] Both report a missing fix and a failed lookup with the messages in their beans, and neither opens or prints anything else.
