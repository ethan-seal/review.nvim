---
# quickfix-review-nvim-q7f6
title: Type a new comment in a float instead of the command-line prompt
status: completed
type: task
priority: normal
created_at: 2026-11-28T15:01:16Z
updated_at: 2026-11-30T03:22:24Z
parent: quickfix-review-nvim-2upo
blocked_by:
    - quickfix-review-nvim-9cgd
    - quickfix-review-nvim-f0lq
---

## Review

**Decision: type a new comment in a float, as `:ReviewEdit` does, instead of on the command line.**
- The float is the edit float: `<CR>` or `:w` adds, `q`/`<Esc>` cancels, the cycle keys change the type. You can leave it with `<C-w>p`, read or change the code, and come back. A comment can have several lines.
- The comment points at the lines as they were when you started it (quickfix-review-nvim-f0lq); code changed meanwhile moves it or marks it outdated, as for any comment [E3].
- `require('review').add_comment(type, range, text)` adds `text` at once, with no float. Nothing else changes.

| Situation | What you'll see |
|---|---|
| `<CR>` or `:w` with text | the float closes; `ISSUE added to <file>:<line>`, as today |
| you close the float with text in it | `review: ISSUE comment was not added (cancelled); the text is in register "` (WARN); the next comment on those lines starts with it |
| the comment can't be saved (for example the review file is locked) | the float stays open; `review: ISSUE comment was not added (<why>); the text is in register "` (WARN) |
| `<CR>` on an empty or all-blank float | it stays open; `Comment text is empty (q to cancel)` (today an empty prompt adds nothing, silently) |

**Breaks or can't be undone:** nothing.

**Not in this bean:** replies (quickfix-review-nvim-1hyn).

**My choices, unconfirmed:** the titles ` ISSUE comment ` and ` ISSUE comment (L3-7) `; the cancel message no longer says the text is kept for that line; the `text` argument; the float's cycle keys leave `<leader>ca`'s type alone; the text no longer goes into the input history.

**Background**: `add_comment` reads the text with `vim.fn.input`, which holds the editor until you answer [E1] [E7]. Tests feed comment text by replacing `vim.fn.input` [E2] [E8].

## The edit

### Commit 1: Split the new-comment write out of add_comment

A local write for a new comment in `edit.lua`, taking the file, type, selection and text and returning `'saved'` with the `<TYPE> added to <file>:<line>` message or `nil` and a reason. `add_comment` prints or warns from its result exactly as today.

### Commit 2: Let add_comment take the comment text

`add_comment(comment_type, range, text)` adds `text` at once through that write, with the same messages. Text that is empty or only whitespace adds nothing; today only `''` is skipped [E5]. The prompt is unchanged. Tests that only feed text pass it instead of replacing `vim.fn.input` [E8]: those relying on `test/init.lua`'s replacement pass `'Test comment'`; the stubs in `test_durability.lua` and `test_storage_dir.lua` (two) and the child Neovim in `test_sync.lua` pass their own text.

### Commit 3: Keep new-comment drafts in compose.lua

`compose.lua` holds drafts by buffer name: get, keep, clear. `add_comment` uses the name `review://new/<utils.path_key(file)>:<start>-<end>` in place of `draft_key`, which goes with the `drafts` table in `edit.lua` [E6]. The prompt, its starting text and its messages are unchanged.

### Commit 4: Write a new comment in the composer float

The new-comment target is a comment to add on lines you chose, in the composer of quickfix-review-nvim-hfo3.

- Its buffer name is commit 3's, kind the type, subject `<TYPE> comment`, verb `added`. Its write is commit 1's, on the selection taken before the float opened (quickfix-review-nvim-f0lq), never the current buffer (the float).
- It opts into drafts: a close with text keeps the draft, the next float with that name starts with it, a write clears it.
- The `text` argument goes through `compose.submit`, so the refusal warning lives only in `compose.lua`; kept text goes to register `"` only [E4].
- `prompt_text` goes, and from the tests the `vim.fn.input` replacement, its restore, `real_input`, and its line in `test/README.md`. The real-prompt tests (`test_comments.lua`), draft-default test (`test_sync.lua`) and failed-add test (`test_persistence.lua`) become float tests.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua test/test_persistence.lua test/test_sync.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 2) `add_comment('ISSUE', nil, 'looks off')` adds that body on the cursor line with no prompt; `'  '` adds nothing.
- [ ] (commit 4) `<leader>ci` opens a float titled ` ISSUE comment `, a visual range ` ISSUE comment (L3-7) `; two lines then `<CR>` add one comment with a two-line body and print `ISSUE added to …`; a cycle key before `<CR>` gives the next type and leaves `<leader>ca`'s type unchanged.
- [ ] (commit 4) Leave with `<C-w>p`, insert two lines above the commented line, start the same add again (it focuses the open float), `<CR>`: the comment shows two lines lower, not outdated.
- [ ] (commit 4) `q` with text: the cancel warning, the text in register `"`; the next float on those lines starts with it, one on another line starts empty; `<CR>` on an empty float stays open with the empty message (replaces the real-prompt and draft-default tests).
- [ ] (commit 4) `store.add` refusing: the float stays open, the warning names the reason, the text in register `"`, through the float and through the `text` argument (rewrites the failed-add test in `test_persistence.lua`).

### Manual

- Make the write read the current buffer instead of the selection and run the inserted-lines test: it fails. Restore it.
- (you) In your config, start a comment, `<C-w>p` to the code and back, then `:wq`: one comment, the code window stays.

## Other steps

- [ ] (commit 2) `*review.add_comment()*` in `doc/review.txt` documents `{text}`.
- [ ] (commit 4) README.md "Enter your comment text" step and `doc/review.txt` usage step 3 describe the float.

---

## Evidence

### Code

**E1.** `edit.lua` `add_comment` reads the text with `prompt_text`, which calls `vim.fn.input`.

**E2.** `test/init.lua` replaces `vim.fn.input` with a function returning `Test comment`, keeps the real one as `real_input`, and restores it in `cleanup_test_environment`.

**E3.** `track.lua` `relocate` maps a comment's anchor lines through the diff from its snapshot to the current content, or searches for them when that snapshot is missing; a comment with no snapshot sha stays at its anchor lines.

**E4.** `edit.lua` `keep_typed` puts the text in register `"` and the `input` history.

**E5.** `edit.lua` `add_comment` writes only when the text is not `''`.

**E6.** `edit.lua` keeps cancelled and refused add text in a module-level `drafts` table keyed by `draft_key`, `utils.path_key(file)` with the line range.

### Lists

**E7.** Only `edit.lua` calls `vim.fn.input` under `lua/`: `grep -rlF "vim.fn.input" lua` → 1 lines, after 0 lines

**E8.** Six test files use `vim.fn.input`: `grep -rlF "vim.fn.input" test --include='*.lua' | wc -l` → prints `6`, after prints `0`
