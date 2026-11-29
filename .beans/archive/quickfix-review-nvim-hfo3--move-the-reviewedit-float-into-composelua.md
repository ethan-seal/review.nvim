---
# quickfix-review-nvim-hfo3
title: Move the :ReviewEdit float into compose.lua
status: completed
type: task
priority: normal
tags:
    - refactor
created_at: 2026-11-29T16:57:51Z
updated_at: 2026-11-29T17:47:28Z
parent: quickfix-review-nvim-2upo
---

## Review

**Refactor: move the edit float out of `open_editor` in `edit.lua` into a new `compose.lua` that saves through a target.**

**For:** quickfix-review-nvim-9cgd (keeps the text of a closed float), quickfix-review-nvim-1hyn (the reply target) and quickfix-review-nvim-q7f6 (the new-comment target): each opens the same float with a different write.

**Not in this bean:** keeping the text of a closed float, or of a save whose comment is gone (quickfix-review-nvim-9cgd).

**Background**: `open_editor` in `edit.lua` builds the edit float itself [E5] and hard-wires what it saves to: its buffer name, the comment's body and kind, and `store.edit` [E2].

## The edit

### Commit 1: Move the edit float into compose.lua

`compose.lua` is the float a comment's text is written in; a target says what the text is for.

- **Target**: buffer name, starting lines, title (default from the kind), optional kind (enables cycle keys), message subject and verb, and a write returning `'saved'`, `'unchanged'` or `'gone'` with an optional message, or `nil` and a reason.
- `compose.open(target)` is `open_editor`'s float unchanged [E2]; a closable float clears modified, so `:wq` still quits.
- `compose.submit(target, text)` runs the write and returns whether the float may close; a refusal keeps the text and warns [E3]. Message order around the close is today's [E1].
- `compose.lua` owns keeping the text, the no-reason fallback, and one keep-and-warn step: `review: <subject> was not <verb> (<reason>); the text is in register "` [E3].
- `edit_comment` and `edit_by_id` build the edit target: name `review://edit/<id>` as today [E6], messages `Comment edited` and `Comment no longer exists` [E1]. Only the `test_comments.lua` helpers change [E4].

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

- [ ] (commit 1) Unchanged: every `:ReviewEdit` float test passes with only the `test_comments.lua` helpers changed.
- [ ] (commit 1) `compose.submit` on a stub target with subject `the reply` and verb `saved`: `'saved'` with a message prints it and may close; `'unchanged'` may close silently; `nil, 'boom'` warns `review: the reply was not saved (boom); the text is in register "`, puts the text in register `"` and keeps the float; `nil` alone gives `(the review could not be changed)`.

### Manual

- Make `compose.submit` warn with a fixed subject and run the stub-target test: it fails. Restore it.

### Code review

The composer never reaches the store: `grep -c "review.store" lua/review/compose.lua` → prints `0`

---

## Evidence

### Code

**E1.** `edit.lua` `open_editor`: a save returns the message to give; `<CR>` closes the float and then prints it, `:w` prints it and then closes on `vim.schedule`. `'edited'` gives `Comment edited`; `'missing'` gives `Comment no longer exists`, without calling `keep_typed`.

**E2.** `edit.lua` `open_editor`, among other window and buffer settings, names the buffer `EDITOR_PREFIX .. id`, fills it from `comment.body`, keeps a pending kind stepped by the cycle keys and shown in the title, strips trailing blank lines, refuses empty text with `Comment text is empty (q to cancel)`, and saves through `store.edit`.

**E3.** `edit.lua` `open_editor`: when `store.edit` returns `nil`, it calls `keep_typed` (register `"` and the `input` history), warns `review: the comment was not edited (<err or UNCHANGED>); the text is in register "`, and the float stays open. `add_comment` calls `keep_typed` and `UNCHANGED` too.

### Lists

**E4.** `test_comments.lua` helpers find the float by the edit buffer prefix: `grep -cF "match('^review://edit/')" test/test_comments.lua` → prints `2`

**E5.** `edit.lua` builds the float itself: `grep -c "nvim_open_win" lua/review/edit.lua` → prints `2`, after prints `1`

**E6.** Five test files name the edit buffer: `rg -l 'review://edit/' test` → 5 lines
