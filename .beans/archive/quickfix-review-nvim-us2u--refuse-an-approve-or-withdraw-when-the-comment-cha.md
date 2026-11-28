---
# quickfix-review-nvim-us2u
title: Refuse an approve or withdraw when the comment changed since the picker drew it
status: scrapped
type: bug
priority: normal
created_at: 2026-11-17T00:47:03Z
updated_at: 2026-11-23T00:48:35Z
---

## Review

**Symptom**: with the approve picker open, an agent's new reply is approved when you pick a row that showed `awaiting approval` or `no reply`, and you see `approved` for a reply you never read.

**Decision: an approve or withdraw applies only to the conversation the picker row showed; any later turn refuses it.**
- A stale read (a check-then-act race between the picker and another writer, here `qfr.lua respond`).
- A row whose comment gained a turn after it was drawn gives the warning the picker already uses, and nothing is written.
- Nothing else changes: a toggle with nothing new since the row was drawn works as today.

| Situation | What you'll see |
|---|---|
| an agent reply, an approve or a withdraw lands on the comment between the picker opening and your pick | `quickfix-review: the approval was not changed`; nothing changes |
| no turn lands in between | `approved` or `unapproved`, as today |

**Breaks or can't be undone:** nothing

**Not in this bean:** when an approve is allowed at all (quickfix-review-nvim-vtaz); showing approval in the views (quickfix-review-nvim-45i7).

**My choices, unconfirmed:** the stale case reuses the existing warning rather than a message of its own.

**Root cause**: the picker decides the direction from the row it drew [E2], but the store checks only whether an approve or withdraw is allowed on the turns as they are when it writes, not whether they are still the turns the row showed [E1].

```
:ReviewApprove   draws row "(no reply)"          last turn: none
qfr.lua respond  appends agent reply R
user             picks the row → set_approve(id, true)
store            not approved, agent has answered → writes approve of R → "approved"
```

**Reproduction**: two comments on one line, neither with a reply; run `:ReviewApprove` with `vim.ui.select` stubbed to `store.respond(<id of the row it picks>, 'R')` before choosing that row (two comments, so the picker opens [E4]) → `approved` is printed and `store.is_approved` of it is true.

**Expected**: `quickfix-review: the approval was not changed`, and it is not approved.

## The edit

### Commit 1: Refuse an approve or withdraw when the comment changed since the picker drew it

`store.set_approve(id, on, seen)` takes the conversation the caller showed, named by its number of turns, which only grows [E3].

- Under the lock, before the existing allowed-check, a turn count other than `seen` returns `'changed'` and writes nothing.
- `seen` is required: a missing one is `'changed'`, so no caller skips the check.
- `edit.approve` passes the turn count of the comment the picker returned, the snapshot its row was drawn from [E2][E4]; `'changed'` falls through to its existing warning.
- Every other caller passes the turn count it read: the `set_approve` calls in `test/test_comments.lua` and `test/test_qf_window.lua`, and the headless `:ReviewApprove` stand-in in `test/test_cli.lua`.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua
scripts/test.sh
```
→ exit 0 for both

- [ ] (commit 1) stale picker: the Reproduction → the warning; not approved; the journal gains no approve event.
- [ ] (commit 1) withdraw raced by a reply: an approved comment's row is drawn, an agent reply lands before the pick → the warning; the comment keeps the new reply and is not approved.
- [ ] (commit 1) store: `set_approve(id, true, <one less than the turn count>)` → `'changed'`; with the turn count → `'replied'`; with none → `'changed'`.

### Manual

- [ ] Negative check: make `set_approve` ignore `seen`, run `scripts/test.sh test/test_comments.lua`, see the stale-picker test fail, restore it.

## Do not

- Do not key on the last turn's `eid`: the turn an old record's `response` becomes has none [E3].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` `set_approve(id, on)` runs its guard under the lock on the comment as it is then: the guard refuses an approve only when the comment is already approved or the agent has not answered, withdraw only when it is not approved; neither is told what the caller showed.


**E2.** `lua/quickfix-review/edit.lua` `M.approve` decides `on` from `approval_state(comment)` of the comment the picker returns, then calls `store.set_approve(comment.id, on)`, printing `approved`/`unapproved` on `'replied'`, `no reply to approve` on `'no_reply'`, and `quickfix-review: the approval was not changed` otherwise.

**E3.** `lua/quickfix-review/store/record.lua` `M.turns(c)` lists an old record's `response` first, as a turn with no `eid`, then `c.replies`. No event shortens or rewrites the turns: reply events only append, `update` writers touch anchor, context or body, and `restore` puts the turns back as they were (`store/reduce.lua`).

**E4.** `lua/quickfix-review/edit.lua` `pick_at_cursor` returns a line's only comment without a picker, and otherwise deep-copies each comment before `vim.ui.select` and hands that copy to the caller.
