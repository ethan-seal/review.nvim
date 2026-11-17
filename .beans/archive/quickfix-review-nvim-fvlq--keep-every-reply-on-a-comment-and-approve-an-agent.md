---
# quickfix-review-nvim-fvlq
title: Keep every reply on a comment and approve an agent's proposed fix
status: completed
type: epic
priority: normal
created_at: 2026-11-14T21:18:09Z
updated_at: 2026-11-17T00:30:04Z
---

## Review

**Decision: a comment keeps every reply as an append-only list of turns, and the user approves an agent's proposed fix with an `approve` turn.**
- Approving means "go ahead with the fix your last reply proposes", not "the code you wrote is good".
- The agent answers with `qfr.lua respond`, fixes what `qfr.lua approved` lists, then replies `Done: …`, which ends the approval.
- The user approves and withdraws with `:ReviewApprove`.

**Breaks or can't be undone:** an older version of the plugin ignores reply entries, so it shows only the answer it last saw and no approvals; a record from `require('quickfix-review').comments()` has no `response` for a new answer (both from quickfix-review-nvim-vtaz).

**Background.** Today a comment has one `body` and one `response`; `qfr.lua respond` overwrites `response`, so earlier answers survive only as `prev` in the journal, and nothing records an approval. The arc first routes every reader of `response` through one accessor, then stores turns, then adds the command, the views and the CLI on top.

## Shared data

Stated here once; quickfix-review-nvim-vtaz implements it, and the other subtasks read it.

- **Reply turn:** `{ eid, ts, author, kind, text }`. `author` is `'user'` or `'agent'`. `kind` is `'reply'`, `'approve'` or `'unapprove'`, and only a user turn may approve or unapprove. `text` is a non-empty string for `reply` and optional otherwise. `eid` and `ts` are the event's own (`log.event`). Each turn is its own `reply` journal event.
- **State version 4:** `STATE_VERSION` in `lua/quickfix-review/reduce.lua` goes from 3 to 4, because an older version ignores `reply` events as `'unknown op'`; a checkpoint with `state_v` 3 is not loaded, and the journal is replayed once.
- **The approve rule:** a comment is approved when its last turn is a user `approve`. Any later turn ends it: the agent's next reply or the user's `unapprove`. There is no approval field, and every reader asks `store.is_approved`.
- **The accessors:** readers see a comment's turns only through `record.turns`, `record.last_agent_text`, `record.turn_line` (quickfix-review-nvim-3dvf) and `store.is_approved` (quickfix-review-nvim-vtaz).

## Subtasks

In dependency order.

| Bean | What | Files touched | Workable today |
|---|---|---|---|
| quickfix-review-nvim-3dvf | read a comment's response through `record.turns` and `last_agent_text` (no behaviour change; 2 commits) | `store/record.lua`, `store.lua`, `edit.lua`, `store/view.lua`, `export.lua`, `cli.lua` | yes |
| quickfix-review-nvim-1p5m | share the cursor-line comment picker between delete and edit (no behaviour change) | `edit.lua` | yes |
| quickfix-review-nvim-vtaz | the `reply` event, state version 4, `store.reply`, `respond` switched over, `store.set_approve` and `is_approved` (3 commits) | `reduce.lua`, `store/record.lua`, `store.lua` | after 3dvf |
| quickfix-review-nvim-mi0i | `:ReviewApprove` and its keymap | `plugin/quickfix-review.lua`, `init.lua`, `config.lua` | after vtaz and 1p5m |
| quickfix-review-nvim-45i7 | show turns and approval in the float, quickfix list, markdown export, history and `qfr.lua export`; `qfr.lua approved`; the docs (3 commits) | `store/record.lua`, `store/view.lua`, `export.lua`, `history.lua`, `cli.lua`, README, help, `docs/journal.md` | after vtaz and mi0i |

quickfix-review-nvim-1p5m is also needed outside this epic, by quickfix-review-nvim-b841 (`:ReviewFix`).

## Shared hazards

- Do not store approval as a field. It is derived from the last turn, so a new agent reply ends it with nothing to clear.
- Do not read `c.response` or inspect turns directly in a view; go through the accessors.
- Do not make replies separate comments with a `reply_to` id: every list, sign, anchor and export would then have to filter them out.

## Acceptance

- [ ] An agent can run `qfr.lua respond` on a comment several times, and every answer is kept in order.
- [ ] The user approves the comment on the cursor line with `:ReviewApprove`, and withdraws it the same way.
- [ ] Approval and every turn show in the float, the quickfix list, the markdown export and `qfr.lua export`.
- [ ] `qfr.lua approved` lists exactly the approved comments, and an agent reply after approval drops the comment from it.
- [ ] The README and `:help quickfix-review` describe the reply-and-approve workflow.
