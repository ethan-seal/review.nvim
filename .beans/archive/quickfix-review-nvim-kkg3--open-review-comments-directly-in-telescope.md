---
# quickfix-review-nvim-kkg3
title: Open review comments directly in Telescope
status: completed
type: task
priority: normal
created_at: 2026-11-18T17:50:23Z
updated_at: 2026-11-22T19:01:12Z
parent: quickfix-review-nvim-4p88
---

## Review

**Decision: A review picker lists comments in Telescope itself; `<leader>rb` stops making a quickfix list.**

- Opening the picker and choosing a comment never create, switch or reorder quickfix lists, so your current list and older ones (`:colder`/`:cnewer`) stay as they were. A review list you opened yourself is still refilled in place when comments change, as today.
- Choosing a comment opens it as `]r` would: on the line the comment is on now, even if lines above it were added or removed, with its preview.
- `]r` and `[r` already never create, switch or reorder a quickfix list [E2]; this bean only pins that with a test. Nothing else changes.

| Situation | What you'll see |
|---|---|
| `<leader>rb`, with or without a quickfix list (the review's own included) | Telescope lists each comment with the text its review-list row shows, with a file preview. Enter opens the comment where it is now, in the real file. |
| `]r` or `[r` with no quickfix list | Moves to the next or previous comment, ordered by file then line, wrapping at the ends. |
| The picker without Telescope installed | One warning, `quickfix-review: Telescope is not installed`. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** removing the plugin's watching of `:cc`/`:cnext` on the review list (quickfix-review-nvim-gerq).

**My choices, unconfirmed:** the entry point is `require('quickfix-review').pick()`; only Enter opens through the plugin, while Telescope's split and tab selections (`<C-x>`, `<C-v>`, `<C-t>`) keep Telescope's own behaviour; Enter from a diff buffer opens the real file, not the comment's line in that revision.

**Background.** `<leader>rb` calls `show_list()`, which makes the review the current quickfix list, then opens Telescope's quickfix picker [E4][E6]. `]r`/`[r` pick the next comment and open its file without going through any quickfix list, so opening the file never moves you to the review list's selected comment instead [E2][E3].

## The edit

### Commit 1: Open a comment through one step shared by ]r and [r

A behaviour-preserving move: the tail of `jump_comment` that opens its target becomes `open_comment(c, lnum, edit)` in `navigate.lua`: when `edit`, the guarded `:edit` of `c.filename`; then the cursor on `lnum` clamped to the buffer; then the deferred preview [E2][E3]. `jump_comment` passes `target`, `line_of[target.id]` and `target.filename ~= file`, so its diff-buffer and symlink behaviour is unchanged.

### Commit 2: Build a review-list row's text in one function

A behaviour-preserving move: the text part of `store/view.lua`'s `view_item` (headline from the position's lines, ` | Response:`, then `[approved]`, `[outdated]`) becomes an exported `row_text(c, p)`, which `view_item` calls [E5].

### Commit 3: Feed a Telescope picker from review comments

`pick()` in `init.lua` builds a Telescope picker over the store's own records from `store.all()`, not `comments()` copies [E1]. Each entry's text is `row_text(c, store.pos(c))`; its preview line is `store.range(c)`. Enter closes the picker, then calls `open_comment(c, store.range(c), edit)`, `edit` false only when the current buffer is the real file `c` is on (matched as `utils.files_match` does). Never Telescope's own file open [E3]. `require('telescope')` happens only inside `pick()`, under `pcall`.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua test/test_qf_window.lua test/test_setup.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) `]r`/`[r` across files with no quickfix list → file-then-line order and wraparound kept, and the quickfix stack is still empty.
- [ ] (commit 3) Pick a comment whose lines shifted, with a non-review quickfix list current → cursor on the shifted line; the list's id, selection, entries and stack depth unchanged.
- [ ] (commit 3) After `show_list()`, the selected entry is on line 10 of a not-yet-read file and its comment has moved to 13; pick the other comment there, now on line 10 → cursor stays on 10, the picked comment.
- [ ] (commit 3) `pick()` with `telescope` unloadable → the warning once; quickfix stack unchanged.

### Manual

- With real Telescope, `<leader>rb`, preview a comment and select it; confirm an unrelated quickfix list remains current. The suite stubs Telescope, so only this checks the real preview and mapping.
- Negative check: in commit 3, open the picked file with a plain `:edit` and `nvim_win_set_cursor` instead of `open_comment`, and see the line-10 test fail (the cursor goes to 13); restore.

## Other steps

- [ ] (commit 3) Document `pick()` in the help and README.
- [ ] (commit 3) In `~/.config/nvim/lua/plugins/editor.lua`, make `<leader>rb` call `require('quickfix-review').pick()` [E6]. The file is in the bare dotfiles repo, committed there, not in this repo.

## Do not

- Do not let Telescope's default select open the file: with the review list current, a read of that file can be taken for a jump to its selected entry, and a picked comment now on that entry's old line is moved to the entry's new line [E3].
- Do not feed entries from `comments()` copies: a copy whose anchor is stale makes the tracker forget the comment's live position [E1].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/init.lua` `comments()` returns copies of `store.all()` records, each with its own anchor and `pos`; `lua/quickfix-review/track.lua` `from_mark` forgets a comment's extmark when the passed record's anchor key differs from the one it was placed with.

**E2.** `lua/quickfix-review/navigate.lua` `jump_comment`:
1. reads comments from `store.all()` and each line from `store.range`, or, in a diff buffer, `utils.range_in` for the shown file, dropping comments that revision does not show;
2. merges symlinked names of the current file with `utils.files_match`;
3. sorts by file then line and picks the next or previous, wrapping;
4. runs `:edit` only when the target is another file, then sets the cursor; it never calls `setqflist` itself.

**E3.** Opening a file and quickfix-jump detection:
1. `navigate.lua` `jump_comment` wraps its `:edit` in `jump.on_event('own_edit_begin')`/`('own_edit_end')`.
2. `buffer_sync.lua` `relocate_buffer` skips `jump.pending` while the state is `own_jump`.
3. `jump.lua` `pending` returns the review list's selected entry when `last_seen` names the current list, that entry is in the buffer, and either its index differs from `last_seen`'s or the read is the file's first.
4. `relocate_buffer` fires `relocated` with that entry when any comment in the buffer moved.
5. `jump.lua` `finish`, scheduled, moves the cursor to the entry's new line only if the cursor is on the entry's old line.

**E4.** `lua/quickfix-review/init.lua` `show_list()` calls `show_seen()`, which calls `store.show()`, making the review the current quickfix list, and fires `seen`, which sets `last_seen`.

**E5.** `lua/quickfix-review/store/view.lua` `view_item` (local) takes a comment and its position and builds the row text from `record.headline` over the position's lines, adding ` | Response:`, then `[approved]` and `[outdated]` prefixes, first lines only.

### Outside

**E6.** `~/.config/nvim/lua/plugins/editor.lua` maps `<leader>rb` to `show_list()` then `telescope.builtin.quickfix()` (read 2026-11-19).
