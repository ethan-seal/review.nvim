---
# quickfix-review-nvim-gpja
title: Approve only a comment whose thread you opened and that has not changed since
status: todo
type: bug
priority: normal
created_at: 2026-11-23T00:48:19Z
updated_at: 2026-11-28T03:48:21Z
---

## Review

**Symptom**: `:ReviewApprove` approves an agent reply you never read: one a sync loaded (only the unchanged sign is redrawn), or one that landed while the picker was open.

**Decision: approve only if you opened the comment and neither its thread nor its code has changed since.**
- Opening means seeing the whole thread in the `:ReviewView` float or the `:ReviewList` preview; Neovim keeps its sha256, with the comment's code, in memory only.
- Every approve, `store.reply` included, is written only if that still matches. Location changes (a save, `:ReviewReanchor`, `:ReviewLoad`) don't count.
- Your own approve or withdraw keeps the comment read. A withdraw needs no opening. Nothing else changes.

| Situation | What you'll see |
|---|---|
| you haven't opened it since Neovim started | `quickfix-review: open the comment (:ReviewView) to read it before approving` |
| its thread or code changed since you opened it, including while the picker was open | `quickfix-review: the comment changed since you opened it; open it again to approve` |
| unchanged since you opened it | `approved`, as today |

**Breaks or can't be undone:** nothing is saved. After a restart, comments must be reopened. Lua approvers (`set_approve`, `store.reply`) must pass a fingerprint.

**Not in this bean:** an approve written to the journal outside the store (not planned). Replaces quickfix-review-nvim-us2u.

**My choices, unconfirmed:** none.

**Terms:** **Fingerprint**: sha256 of a comment's type, text, each turn's author, kind and text, and its code lines. Code: `store.fingerprint`.

**Root cause**: the store checks only whether an approve is allowed now [E1]; nothing records which thread you read [E4]; the direction comes from a copy [E2] [E3].

```
float            you read C: no reply
qfr.lua respond  appends R
CursorHold sync  loads R; C's sign unchanged
:ReviewApprove   one comment → approve of R → "approved"
```

**Reproduction**: one comment, no reply. Run `:ReviewView`, then `store.respond(id, 'R')`, then `:ReviewApprove`. Result: `approved` is notified, and `store.is_approved(store.get(id))` is true.

**Expected**: the "changed since you opened it" warning, and the comment is not approved.

## The edit

### Commit 1: Add a fingerprint of a comment's thread and code

- `track.code(c)` returns the lines of `track.pos(c)`, read from the same source the position came from: the loaded buffer, else the file on disk. A missing file gives `{}` [E6].
- `record.fingerprint(c, code)` is the sha256 hex of `vim.json.encode` of `{ kind, body, { { author, kind, text }, … }, code }`, over `record.turns(c)` [E5]. Arrays only, so key order can't matter, and a missing text is `vim.NIL`.
- `store.fingerprint(c)` is `record.fingerprint(c, track.code(c))`.

### Commit 2: Approve only a comment you opened that has not changed since

- `edit.lua` keeps `seen[id]` in memory, set by `M.mark_seen(c)` to `store.fingerprint(c)`; an entry stays until replaced. `view_comment` and `picker_preview.lua`'s `thread_part` call it for each comment whose thread they draw [E4] [E8].
- `append_turn` checks every user `approve` turn: under the lock, before the guard, a `seen` other than `store.fingerprint(c)` returns `'changed'` [E1]. With `'replied'` it also returns the fingerprint after the write, built from the same thread plus the new turn and the same code. `store.reply(id, author, kind, text, seen)` and `set_approve(id, on, seen)` pass `seen` through; a withdraw passes it unchecked.
- `edit.approve`, approving: no `seen[id]` gives the first message; `'changed'` gives the second. After `'replied'`, it sets `seen[id]` to the returned fingerprint when one is given.
- Other approving callers pass `store.fingerprint(store.get(id))` [E7].

## Why it holds

**Property:** an approve is written only for a thread and code you had on screen.

- **Seen at drawing:** `seen` is computed from the table the float or the preview draws, when it draws it [E4].
- **Check and write under one lock:** the check runs after the sync, in the same lock as the append [E1]. It sits in `append_turn`, so `store.reply` can't skip it.
- **After-write fingerprint from the check's own inputs:** the live thread matched `seen`, so it plus your turn is the thread after the write. A fresh read could include turns or code that changed afterwards.

**Not covered:** a thread scrolled out of the float or preview counts as seen. A code edit landing between the check and the append is missed, because file writes don't take the lock.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua test/test_picker.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) fingerprint: a `vim.deepcopy`, a legacy `response` equal to a `replies` turn, and the comment moved by lines inserted above it keep the fingerprint. A change of type, text, any turn's author, kind or text, or the text of a commented line changes it.
- [ ] (commit 2) never opened: `:ReviewApprove` gives the first message, and no event is written.
- [ ] (commit 2) changed after opening: the Reproduction, a reply landing while a two-comment picker is open, and an edit of the commented line in its buffer all give the second message; the comment is not approved.
- [ ] (commit 2) still seen: opened in the `:ReviewList` preview, then `store.reload()` and a re-anchor; `:ReviewApprove` gives `approved`.
- [ ] (commit 2) own toggle: after opening, approve, withdraw, approve with no reopen gives `approved`, `unapproved`, `approved`.
- [ ] (commit 2) `store.reply(id, 'user', 'approve', nil, seen)`: a missing or stale `seen` returns `'changed'` and writes nothing; the current one returns `'replied'`.

### Manual

- Make `append_turn` skip the check, run `scripts/test.sh test/test_comments.lua`, see the Reproduction test fail, then restore it. A test cannot show that it fails against broken code.

### Code review

- Each rule in Why it holds holds in the finished code.

## Other steps

- [ ] (commit 2) Put the property and the three rules in a comment above the check in `append_turn`.
- [ ] (commit 2) README.md "Replies and approval" and the `*:ReviewApprove*` entry in `doc/quickfix-review.txt`: approving needs the comment opened since its thread or code last changed.

## Do not

- Do not set `seen` from `store.get` after a write, or anywhere but where a thread is drawn. That marks unread turns as read and breaks "Seen at drawing".
- Do not put `eid`, `ts`, `created_at`, the anchor or line numbers in the fingerprint. A save or re-anchor would then refuse.
- Do not clear `seen` on sync. `:ReviewApprove` syncs before it checks [E3], and CursorHold syncs every few seconds, so every approve would be refused. A stale entry is harmless: it no longer matches.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua`, in order:
1. `append_turn` runs `mutate`, which syncs under the lock.
2. It calls `guard(c)` on `view.view_of(journal.get(id), …)`.
3. It appends the `reply` event in the same lock.
`set_approve`'s guard refuses an approve only when the comment is already approved or the agent has not answered. `M.reply` calls `append_turn` with no guard.

**E2.** `lua/quickfix-review/edit.lua` `M.approve` decides `on` from `approval_state(comment)` of the copy `pick_at_cursor` hands it, then calls `store.set_approve(comment.id, on)` and notifies the result.

**E3.** `lua/quickfix-review/edit.lua` `pick_at_cursor` syncs through `comments_on_line`, deep-copies each match, and calls `on_pick` at once for one match or from `vim.ui.select` for several.

**E4.** `lua/quickfix-review/edit.lua` `M.thread_lines(c, width)` draws the headline and each turn of `store.turns(c)`. `view_comment` and `lua/quickfix-review/picker_preview.lua` `thread_part` call it. Nothing records what was drawn.

**E5.** `lua/quickfix-review/store/record.lua` `M.turns(c)` returns `{ author, kind, text }` per turn: a legacy `response` first, then `replies`.

**E6.** `lua/quickfix-review/track.lua` `M.pos(c)` computes the position on `source_of(c)`: the loaded buffer holding the file (its tracking extmark's), else the file on disk.

### Lists

**E7.** The `set_approve` calls per file:
```sh
rg -c --sort path "set_approve\(" lua test
```
```expect
lua/quickfix-review/edit.lua:1
lua/quickfix-review/store.lua:1
test/test_cli.lua:1
test/test_comments.lua:17
test/test_picker.lua:3
test/test_relocate.lua:1
```

**E8.** `thread_lines` has two callers besides its definition:
```sh
rg -c --sort path "thread_lines\(" lua
```
```expect
lua/quickfix-review/edit.lua:2
lua/quickfix-review/picker_preview.lua:1
```
