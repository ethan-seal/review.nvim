---
# quickfix-review-nvim-9cgd
title: Keep the text of a closed :ReviewEdit float
status: draft
type: task
priority: normal
created_at: 2026-11-28T15:00:39Z
updated_at: 2026-11-28T21:10:59Z
parent: quickfix-review-nvim-2upo
---

## Review

**Decision: closing the `:ReviewEdit` float with changed text, or saving it after its comment is gone, keeps your text in register `"` with a warning.**
- Lost typed text: today both cases drop it without keeping it [E1] [E2].
- The float's keys, title, footer and saving behave as today.
- Later, the same float will be used to type new comments and `:ReviewReply` replies. Nothing else changes now.

| Situation | What you'll see |
|---|---|
| you close the float after changing its text: `q`, `<Esc>`, or any other way the window goes | the comment is unchanged; `quickfix-review: the comment was not edited (cancelled); the text is in register "` (WARN) |
| you save, but the comment was deleted while the float was open | the float closes; `quickfix-review: the comment was not edited (the comment no longer exists); the text is in register "` (WARN), in place of `Comment no longer exists` |
| you close the float without changing its text | it closes silently, as today |

**Breaks or can't be undone:** nothing.

**Not in this bean:** typing a new comment in the float (quickfix-review-nvim-q7f6) and `:ReviewReply` (quickfix-review-nvim-1hyn).

**My choices, unconfirmed:** the two messages; `cancelled` as the reason for any close; only changed text warns.

**Background**: `open_editor` in `edit.lua` builds the edit float itself [E6] and hard-wires what it saves to: its buffer name, the comment's body and kind, and `store.edit` [E3].

## The edit

### Commit 1: Move the edit float into compose.lua

`compose.lua` is the float a comment's text is written in; a target says what the text is for. It never reaches the store.

- **Target**: buffer name, starting lines, an optional kind (cycle keys), a title built from the kind, its messages' subject and verb (`the comment`, `edited`), and a write returning `'saved'`, `'unchanged'`, `'gone'` (each with any message) or `nil` and a reason.
- **`compose.open(target)`** opens the float, or focuses the one with that exact name, taking over `open_editor`'s window, buffer and key handling unchanged [E3].
- **`compose.submit(target, text)`** runs the write and gives its message: a refusal warns and keeps the text [E4]; `'gone'` prints `Comment no longer exists` [E2]. It returns whether the float may close.
- `compose.lua` owns the text-keeping helper and the no-reason fallback [E4]; the add prompt uses them from there.
- `edit_comment` and `edit_by_id` build the edit target. The editor test helpers in `test_comments.lua` find any composer buffer [E5].

### Commit 2: Keep the text of an edit float that is closed or whose comment is gone

- When the float's buffer goes away holding text that is non-empty and differs from what it opened with, last saved, or last kept, the composer keeps the text and warns `quickfix-review: <subject> was not <verb> (cancelled); the text is in register "`. The composer's own replacement of a windowless buffer with the same name does not warn.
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

- [ ] (commit 1) The `:ReviewEdit` float tests pass with only their helpers changed.
- [ ] (commit 2) `q` and `<Esc>` after changing the text: body unchanged, no update logged, one WARN with `(cancelled)`, the text in register `"` (extends "q after changing the text closes the float and logs nothing").
- [ ] (commit 2) `:q!` in the float after changing the text: the same warning and register.
- [ ] (commit 2) Closing without a change, and closing after a successful `:w`: no warning.
- [ ] (commit 2) The comment removed while the float is open, then `<CR>`: the float closes, exactly one WARN, the gone warning, the text in register `"`, no update logged; `test_sync.lua` ":ReviewEdit on a comment another Neovim deleted says so and logs nothing" expects the same in place of the print.

### Manual

- Remove the warning from the close handling and run the `q` test: it fails. Restore it.

### Code review

The composer never reaches the store: `grep -c "quickfix-review.store" lua/quickfix-review/compose.lua` → prints `0`

## Other steps

- [ ] (commit 2) In `doc/quickfix-review.txt` under `*:ReviewEdit*` and the `:ReviewEdit` row of README.md, say that closing with changed text keeps it in register `"`.

## Do not

- Do not warn from the `q` mapping alone: `:q!`, `:close` and `<C-w>o` close the window too, and the buffer is wiped with it [E1].

---

## Evidence

### Code

**E1.** `edit.lua` `open_editor`: `q` and `<Esc>` close the window without reading its buffer, and the buffer has `bufhidden=wipe`.

**E2.** `edit.lua` `open_editor`: when `store.edit` returns `'missing'`, the float closes and prints `Comment no longer exists`, without calling `keep_typed`.

**E3.** `edit.lua` `open_editor`, among other window and buffer settings, names the buffer `EDITOR_PREFIX .. id`, fills it from `comment.body`, keeps a pending kind stepped by the cycle keys and shown in the title, strips trailing blank lines, refuses empty text with `Comment text is empty (q to cancel)`, saves through `store.edit`, and defers the close after `:w` with `vim.schedule`.

**E4.** `edit.lua` `open_editor`: when `store.edit` returns `nil`, it calls `keep_typed` (register `"` and the input history), warns `quickfix-review: the comment was not edited (<err or UNCHANGED>); the text is in register "`, and the float stays open. `add_comment` calls `keep_typed` and `UNCHANGED` too.

### Lists

**E5.** `test_comments.lua` helpers find the float by the edit buffer prefix: `grep -cF 'quickfix%-review://edit/' test/test_comments.lua` → prints `2`

**E6.** `edit.lua` builds the float itself: `grep -c "nvim_open_win" lua/quickfix-review/edit.lua` → prints `2`, after prints `1`
