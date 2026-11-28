---
# quickfix-review-nvim-1hyn
title: Add :ReviewReply to reply to the comment at the cursor
status: draft
type: feature
priority: normal
created_at: 2026-11-23T00:16:50Z
updated_at: 2026-11-28T21:10:59Z
parent: quickfix-review-nvim-2upo
blocked_by:
    - quickfix-review-nvim-9cgd
---

## Review

**Decision: add `:ReviewReply [text]`, which adds your reply to the comment on the line you are on, typed in a float.**
- A comment's thread can show `You: <text>` replies, but you can't add one from Neovim [E3] [E7].
- The float works like the `:ReviewEdit` float: `<CR>` or `:w` saves, `q`/`<Esc>` cancels, and you can leave it and come back. A reply can have several lines [E3]. `:ReviewReply <text>` saves at once.
- You see `You: <text>` in `:ReviewView`, the picker preview and the export [E3]. A reply to an approved comment ends the approval [E2].
- The comment is chosen as `:ReviewApprove` chooses it: none on the line prints `No comment on this line`; several open a picker titled `Reply to which comment?` [E4]. New option `keymaps.reply`, default `false`. Nothing else changes.

| Situation | What you'll see |
|---|---|
| you save the float with text, or run `:ReviewReply <text>` | `replied`; the thread ends `You: <text>` |
| you close the float with text in it | nothing is written; `quickfix-review: the reply was not saved (cancelled); the text is in register "` (WARN) |
| the comment was deleted before you saved | the float closes; `quickfix-review: the reply was not saved (the comment no longer exists); the text is in register "` (WARN) |
| the review can't be written | the float stays open; `quickfix-review: the reply was not saved (<why>); the text is in register "` (WARN), `<why>` being `the review could not be changed` when no reason is known |

**Breaks or can't be undone:** nothing. The reply is the same kind of reply the review already saves, reloads and exports [E1] [E3].

**Not in this bean:** replying from the `:ReviewView` float or the Telescope picker; a cancelled reply reopening with its text, as new comments do (quickfix-review-nvim-q7f6); a `qfr.lua` command that writes a user reply (none planned).

**My choices, unconfirmed:** the name `:ReviewReply`; the optional `text` argument; the float title ` Reply `; the picker title; the messages above; `keymaps.reply` defaulting to `false`; a reply ending an approval (an existing rule).

## The edit

### Commit 1: Add :ReviewReply to reply to the comment at the cursor

`edit.reply(text)` is the cursor command for a user reply, written through the composer of quickfix-review-nvim-9cgd: exported as `require('quickfix-review').reply`, registered as `ReviewReply` (`nargs = '?'`), mapped from `keymaps.reply` [E5].

- It chooses with `pick_at_cursor({ prompt = 'Reply to which comment?' }, …)` and keeps only `comment.id` [E4].
- The reply target, in the target contract of quickfix-review-nvim-9cgd: buffer name `quickfix-review://reply/<id>`, empty start, title ` Reply `, no kind, subject `the reply`, verb `saved`. Its write calls `store.reply(id, 'user', 'reply', text)` [E1]: `'replied'` is saved with the message `replied`, `'missing'` is gone, `nil, err` is refused. `<CR>` on an empty float says `Comment text is empty (q to cancel)`, as the composer does for every target.
- A non-blank `text` argument goes to `compose.submit` with that target and opens nothing; otherwise `compose.open` opens the float.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

Tests in `test/test_comments.lua`, after the `:ReviewApprove` tests, with `capture_notify`, a stubbed `vim.ui.select` and the composer helpers [E6]:

- [ ] (commit 1) The only comment on the line, with an agent reply, approved: the float is current, named `quickfix-review://reply/<id>`; `looks good` then `<CR>` prints `replied`, `turn_list` ends `agent:reply:… user:approve:nil user:reply:looks good`, the turn line is `You: looks good`, and it is no longer approved; `<CR>` on an empty float first keeps it open with the empty message.
- [ ] (commit 1) Two lines saved with `:w`: one turn whose text holds both, and `:ReviewView` shows both lines.
- [ ] (commit 1) `:ReviewReply looks good` writes `looks good` and opens no float.
- [ ] (commit 1) Two comments on the line: the picker is titled `Reply to which comment?` and only the chosen comment gains the turn; a stub answering after the command returns still opens the float for it; a cancelled picker opens nothing and says nothing.
- [ ] (commit 1) `q` after typing `hi`: nothing written, `hi` in register `"`, the cancel warning; `q` on an empty float: silent.
- [ ] (commit 1) The comment removed while the float is open, then `<CR>`: the float closes, the deleted-comment warning, no reply event, the text in register `"`.
- [ ] (commit 1) `store.reply` stubbed to return `nil, 'boom'`: the float stays open with `quickfix-review: the reply was not saved (boom); the text is in register "` at WARN; through `:ReviewReply x` the same warning and no float.

### Manual

- Change the author in the `store.reply` call to `'agent'` and see the first test fail on the turn list. Revert.
- (you) With telescope-ui-select or dressing.nvim, put two comments on a line, run `:ReviewReply` and pick one: the float opens focused and the reply lands on the picked comment. The test stub does not exercise a real picker's window and mode handling.

### Code review

- `edit.reply` reuses `pick_at_cursor` and the composer. It adds no second way to choose a comment or read text.

## Other steps

- [ ] (commit 1) Document `:ReviewReply` and `keymaps.reply`: in README.md under "Replies and approval" and the keymap list, and in `doc/quickfix-review.txt` next to `*:ReviewApprove*`, in the keymap defaults and under `*quickfix-review-replies*`.

## Do not

- Do not call `store.respond`: it writes an agent turn, so your reply would show as `Agent:` [E1] [E3].
- Do not read the comment under the cursor again when the float saves. The cursor may have moved, so the reply would land on another comment [E4].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` `M.reply(id, author, kind, text)` appends one `reply` event. It returns `'replied'`, `'missing'` when no live comment has the id, or `nil` (with a reason when one is known) when the turn is malformed or the write refused. `M.respond(id, text)` calls `M.reply(id, 'agent', 'reply', text)`. `lua/quickfix-review/reduce.lua` `valid_turn`, for a turn with a valid eid, ts and author, rejects a `reply` only when its text is not a string or is `''`; `handlers.reply` replays each valid turn on a live comment once per eid.

**E2.** `lua/quickfix-review/store/record.lua` `M.is_approved(c)` is true only when the last turn has author `user` and kind `approve`.

**E3.** `lua/quickfix-review/store/record.lua` `M.turn_line(t)` renders a user `reply` turn as `You: <text>` and an agent one as `Agent: <text>`. `:ReviewView` and the picker preview show it through `edit.thread_lines` in `lua/quickfix-review/edit.lua`, which splits each turn at newlines before wrapping; `lua/quickfix-review/export.lua` calls `store.turn_line` and indents the continuation lines of a multi-line item.

**E4.** `lua/quickfix-review/edit.lua` `pick_at_cursor(opts, on_pick)`, in order:
1. copies each comment on the cursor line, with its headline, before any picker opens;
2. with none, prints `opts.none` or `no_comment_message()`: `No comment on this line`, or a diff-buffer variant when the diff buffer hides a comment on the file;
3. with one, calls `on_pick` at once;
4. with several, opens `vim.ui.select` titled `opts.prompt`, and a cancel calls nothing.
It says to act on `comment.id` only.

**E5.** `plugin/quickfix-review.lua` registers `ReviewApprove` calling `require('quickfix-review').approve()`. `lua/quickfix-review/init.lua` sets `M.approve = edit.approve` and maps `keymaps.approve` when set. `lua/quickfix-review/config.lua` defaults: `approve = '<leader>cA'`, `reanchor = false`, `fix = false`.

**E6.** `test/test_comments.lua` `review_approve` stubs `vim.ui.select` and collects messages via `capture_notify`.

### Lists

**E7.** No Lua under `lua/` writes a user reply turn:
```sh
rg "'user', 'reply'" lua
```
→ exit 1
