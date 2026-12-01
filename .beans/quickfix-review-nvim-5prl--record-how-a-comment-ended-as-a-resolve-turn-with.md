---
# quickfix-review-nvim-5prl
title: Record how a comment ended as a resolve turn, with qfr.lua resolve
status: scrapped
type: task
priority: normal
created_at: 2026-11-30T05:34:06Z
updated_at: 2026-11-30T05:52:55Z
---

## Review

**Decision: an agent records how a comment ended as a resolution line in the comment's conversation, written with `qfr.lua resolve`.**
- A new kind of conversation entry: an outcome from a fixed list plus a note, shown wherever the conversation is.
- Nothing else changes: answers, approvals and `respond` behave as today.

| Situation | What you'll see |
|---|---|
| `qfr.lua resolve <id> fixed 'Removed the option.'` | Exit 0. The conversation ends with `Agent: resolved (fixed): Removed the option.`; in `qfr.lua export` that entry has `kind` `resolve`, `outcome` `fixed` |
| A comment resolved after you approved it | No longer approved; `:ReviewApprove`'s picker labels it `resolved`; export's `response` stays the agent's last answer |
| An outcome not in the list | Exit 2: `review: unknown outcome <x>: use fixed, fixed-differently, user-changed-mind, agent-was-right or skipped` |
| An id with no live comment | Exit 1: `review: no comment with id <id>` |

**Breaks or can't be undone:** older versions ignore resolutions, so an approved-then-resolved comment still reads as approved there.

**Not in this bean:** a resolved state that hides or filters comments (not planned).

**My choices, unconfirmed:** the kind `resolve`; the outcome names `fixed`, `fixed-differently`, `user-changed-mind`, `agent-was-right`, `skipped`; a required note; the display `Agent: resolved (<outcome>): <note>`; a resolution ending an approval; the picker label `resolved` (approving there re-approves the last answer); both messages.

**Background.** A turn is a `reply` event whose kind must be `reply`, `approve` or `unapprove`, and only `eid`, `ts`, `author`, `kind` and `text` are kept from it [E1]; the write path builds the turn from those fields in three places [E4], so an outcome would be dropped. The agent's newest turn of any kind counts as its answer, and the approve picker reads any agent turn last as awaiting approval [E2]. Resolutions live today only as agent replies prefixed `Resolution:`, which `review-export` renders specially [E7]. `qfr.lua` has no command to write one [E6].

## The edit

### Commit 1: Copy a conversation turn's fields in one place

No behaviour change. `reduce.turn(t)` returns the fields a turn keeps; `handlers.reply` and `parse_replies` build their turns with it [E1]. `append_turn` takes one turn table `{ author, kind, text }` and passes it to the validity check, the fingerprint preview and the reply event [E4]; `store.reply` and `store.set_approve` pass one.

### Commit 2: Add a resolve turn that records how a comment ended

A resolution is a turn: author `agent`, kind `resolve`, `outcome` one of the five names, `text` a non-empty note.

- `reduce.valid_turn` accepts it and `reduce.turn` keeps `outcome`; the `review.Turn` annotation gains both.
- `store.resolve(id, outcome, text)` appends it via `append_turn`, returning `'resolved'`, `'missing'`, or nil and a reason.
- `last_agent_text` returns the newest `reply` only, so its readers keep meaning the last answer [E2].
- `awaits_approval` is false when the last turn is not a `reply`; the picker labels a resolution-last comment `resolved` [E2].
- `is_approved` is unchanged: a resolution is a later turn, so it ends an approval [E3].
- `turn_line` shows `Agent: resolved (<outcome>): <note>`; `:ReviewHistory`'s row shows the outcome before the note [E5]; the fingerprint includes the outcome.

### Commit 3: Add qfr.lua resolve

`qfr.lua resolve <id> <outcome> <note>` calls `store.resolve` and exits 0, 1 or 2 with the messages in the table [E6]. Each `replies` entry in `export` carries `outcome` for a resolution. README, `:help review` and `docs/journal.md` (Reply events) describe the turn and the command.

## Verify

### Tests

- `scripts/test.sh test/test_reduce.lua test/test_comments.lua test/test_cli.lua` → exit 0
- `scripts/test.sh` → exit 0

- [ ] (commit 2) a resolve event replays into the comment's turns with its outcome and note, and survives a full reload
- [ ] (commit 2) a resolve event by a user, without a note, or with an unknown outcome is ignored as invalid and changes nothing
- [ ] (commit 2) resolving an approved comment ends the approval; its answer stays the agent's last reply, even one ending `Recommendation: …`; it does not await approval
- [ ] (commit 3) `resolve` exits 0, prints nothing, and `export` shows the turn with `kind` `resolve` and its `outcome`
- [ ] (commit 3) `resolve` with an unknown outcome exits 2 and with an unknown id exits 1, each with its message on stderr and nothing written

### Manual

- Resolve a comment with `qfr.lua resolve`, open it with `:ReviewView` and run `:ReviewApprove` on it: the float's last line and the picker's `resolved` label are drawn UI, not covered by the suite.
- Break `valid_turn` to accept a user-authored resolve and see the commit 2 invalid-event test fail.

## Other steps

- [ ] (commit 3) In `~/.claude/commands/rv.md` and `rv-check.md`, record each resolution with `qfr.lua resolve <id> <outcome> '<note>'` instead of `respond <id> 'Resolution: …'`; in `~/.local/bin/review-export`, render `kind` `resolve` turns as `**Resolution:** <outcome>: <note>` and drop the `Resolution:` prefix rule [E7].

## Do not

- Do not read a resolution's outcome out of its text: older records and the interim `Resolution:` replies are plain answers, and stay so.

---

## Evidence

### Code

**E1.** `reduce.lua` `valid_turn` accepts only the kinds `reply`, `approve` and `unapprove`, and `handlers.reply` stores a turn as `eid`, `ts`, `author`, `kind`, `text`; `store/record.lua` `parse_replies` copies the same five fields.

**E2.** `store/record.lua` `last_agent_text` returns the newest agent turn's text whatever its kind, and `cli.lua` (export's `response`), `store/view.lua` (the list row) and `store.lua` `set_approve` (the `no_reply` guard) read it; `awaits_approval` checks the last turn's author and text, not its kind; `edit.lua` `approval_state` reads any agent turn last as `awaiting approval`, and the picker approves when that state is not `approved`.

**E3.** `store/record.lua` `is_approved` is true exactly when the last turn is a user's `approve`.

**E4.** `store.lua` `append_turn` takes `author`, `kind` and `text` as separate arguments and builds a turn from them for the `valid_turn` check, the fingerprint preview and the `reply` event.

**E5.** `history.lua` `reply_text` shows a reply event as `<author> <kind>`, plus `: <text>`.

### Lists

**E6.** `cli.lua` has no `resolve` command: `grep -c "'resolve'" lua/review/cli.lua` → prints `0`, after prints `1`

### Outside

**E7.** As of 2026-11-30, `~/.claude/commands/rv.md` and `rv-check.md` tell the agent to record a resolution as `respond <id> 'Resolution: <outcome>. <note>'`, and `~/.local/bin/review-export` renders an agent reply starting `Resolution:` as a `**Resolution:**` line (files outside this repo, read on that date).
