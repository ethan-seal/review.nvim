---
# quickfix-review-nvim-9cgd
title: Keep the text of a closed :ReviewEdit float
status: draft
type: task
priority: normal
created_at: 2026-11-28T15:00:39Z
updated_at: 2026-11-29T16:58:36Z
parent: quickfix-review-nvim-2upo
blocked_by:
    - quickfix-review-nvim-hfo3
---

## Review

**Decision: closing the `:ReviewEdit` float with changed text, or saving it after its comment is gone, keeps your text in register `"` with a warning.**
- Lost typed text: today both cases drop it without keeping it [E1] [E2].
- The float's keys, title, footer and saving behave as today.
- Every float the composer opens gets this, so new comments and `:ReviewReply` replies will too. Nothing else changes now.

| Situation | What you'll see |
|---|---|
| you close the float after changing its text: `q`, `<Esc>`, or any other way the window goes | the comment is unchanged; `review: the comment was not edited (cancelled); the text is in register "` (WARN) |
| you save, but the comment was deleted while the float was open | the float closes; `review: the comment was not edited (the comment no longer exists); the text is in register "` (WARN), in place of `Comment no longer exists` |
| you close the float without changing its text | it closes silently, as today |

**Breaks or can't be undone:** nothing.

**Not in this bean:** moving the float into the composer (quickfix-review-nvim-hfo3); typing a new comment in the float (quickfix-review-nvim-q7f6) and `:ReviewReply` (quickfix-review-nvim-1hyn).

**My choices, unconfirmed:** the two messages; `cancelled` as the reason for any close; only changed text warns.

**Background**: the edit float closes on `q` and `<Esc>` without reading its buffer, which is wiped with the window [E1], and a save whose comment is gone prints a message and keeps nothing [E2]. quickfix-review-nvim-hfo3 moves both, unchanged, into the composer in `compose.lua`.

## The edit

### Commit 1: Keep the text of an edit float that is closed or whose comment is gone

- When the float's buffer goes away holding text that is non-empty and differs from what it opened with, last saved, or last kept, the composer keeps the text and warns `review: <subject> was not <verb> (cancelled); the text is in register "`. The composer's own replacement of a windowless buffer with the same name does not warn.
- `'gone'` keeps the text and warns with the reason `the comment no longer exists`, once, in place of the print.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua test/test_sync.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) `q` and `<Esc>` after changing the text: body unchanged, no update logged, one WARN with `(cancelled)`, the text in register `"` (extends "q after changing the text closes the float and logs nothing").
- [ ] (commit 1) `:q!` in the float after changing the text: the same warning and register.
- [ ] (commit 1) Closing without a change, and closing after a successful `:w`: no warning.
- [ ] (commit 1) The comment removed while the float is open, then `<CR>`: the float closes, exactly one WARN, the gone warning, the text in register `"`, no update logged; `test_sync.lua` ":ReviewEdit on a comment another Neovim deleted says so and logs nothing" expects the same in place of the print.

### Manual

- Remove the warning from the close handling and run the `q` test: it fails. Restore it.

## Other steps

- [ ] (commit 1) In `doc/review.txt` under `*:ReviewEdit*` and the `:ReviewEdit` row of `./README.md`, say that closing with changed text keeps it in register `"`.

## Do not

- Do not warn from the `q` mapping alone: `:q!`, `:close` and `<C-w>o` close the window too, and the buffer is wiped with it [E1].

---

## Evidence

### Code

**E1.** `edit.lua` `open_editor`: `q` and `<Esc>` close the window without reading its buffer, and the buffer has `bufhidden=wipe`.

**E2.** `edit.lua` `open_editor`: when `store.edit` returns `'missing'`, the float closes and prints `Comment no longer exists`, without calling `keep_typed`.
