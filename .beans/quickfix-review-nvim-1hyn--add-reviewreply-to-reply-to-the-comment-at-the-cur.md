---
# quickfix-review-nvim-1hyn
title: Add :ReviewReply to reply to the comment at the cursor
status: draft
type: feature
created_at: 2026-11-23T00:16:50Z
updated_at: 2026-11-23T00:16:50Z
---

## Review

**Decision: add `:ReviewReply [text]`, which adds your reply to the comment on the line you are on.**
- A comment's thread can show `You: <text>` replies, but you can't add one from Neovim [E1] [E8].
- You see `You: <text>` in `:ReviewView`, the picker preview and the export [E3]. A reply to an approved comment ends the approval: a comment is approved only while your approval is the last entry in its thread [E2].
- The comment is chosen as `:ReviewApprove` chooses it: no comment on the line prints `No comment on this line`; several open a picker titled `Reply to which comment?` [E4]. Without `text` it prompts `Reply: `.
- New option `keymaps.reply`, default `false` (no mapping). Nothing else changes.

| Situation | What you'll see |
|---|---|
| you enter text at the prompt, or pass it as `:ReviewReply <text>` | `replied`; the thread ends `You: <text>` |
| you cancel the prompt or picker, or enter only blanks | nothing is written. A cancel after typing warns `quickfix-review: reply not saved (cancelled); the text is in register "` |
| the comment was deleted while you typed | `quickfix-review: the comment no longer exists; the reply is in register "` (WARN) |
| the review can't be written | `quickfix-review: the reply was not saved (<why>); the text is in register "` (WARN) [E5] |

**Breaks or can't be undone:** nothing. The reply is the same kind of reply the review already saves, reloads and exports [E1] [E3].

**Not in this bean:** multi-line replies, replying from the `:ReviewView` float or the Telescope picker, and a `qfr.lua` command that writes a user reply (none planned).

**My choices, unconfirmed:** the name `:ReviewReply`; the optional `text` argument; the prompt `Reply: `; the picker title; the four messages above; `keymaps.reply` defaulting to `false`; blank text counting as a cancel; a reply ending an approval (an existing rule).

## The edit

### Commit 1: Add :ReviewReply to reply to the comment at the cursor

`edit.reply(text)` is the cursor command for a user reply: exported as `require('quickfix-review').reply`, registered as `ReviewReply` (`nargs = '?'`), mapped from `keymaps.reply` [E6].

- It chooses with `pick_at_cursor({ prompt = 'Reply to which comment?' }, …)`, then acts on `comment.id` only [E4].
- A non-blank `text` argument is written at once; otherwise `prompt_text('Reply: ')` asks [E5]. Blank text writes nothing (the store rejects only `''` [E1]). A cancel with typed text calls `keep_typed` and warns.
- It calls `store.reply(id, 'user', 'reply', text)` through the `store` table, text as typed [E1]: `'replied'` → `vim.notify('replied')`; `'missing'` → the deleted-comment warning; `nil, err` → the not-saved warning with `err or UNCHANGED`, as `edit_comment` does [E5]. Both warnings call `keep_typed` first.
- When `on_pick` runs after `pick_at_cursor` has returned, the prompt opens from `vim.schedule`; called synchronously, it prompts at once [E4].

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

Tests in `test/test_comments.lua`, after the `:ReviewApprove` tests, through a new `review_reply(args, choose)` helper shaped like `review_approve`, with `capture_notify` and a stubbed `vim.ui.select` [E7]:

- [ ] (commit 1) a reply to the only comment on the line, which was approved: the prompt is `Reply: `, the message is `replied`, `turn_list` ends `user:approve:nil user:reply:Test comment`, the turn line is `You: Test comment`, and it is no longer approved
- [ ] (commit 1) a `vim.ui.select` stub that answers after the command returns: after `vim.wait`, the prompt has opened and the reply is on the chosen comment
- [ ] (commit 1) `:ReviewReply looks good` writes `looks good` without calling `vim.fn.input`
- [ ] (commit 1) two comments on the line: the picker is titled `Reply to which comment?` and only the chosen comment gains the turn; a cancelled picker writes nothing and says nothing
- [ ] (commit 1) the real prompt fed `hi<Esc>` writes nothing, puts `hi` in register `"` and warns with `cancelled`; fed `<CR>` or `   <CR>`, it writes nothing and says nothing
- [ ] (commit 1) the comment deleted from inside the stubbed prompt gives the deleted-comment warning, writes no reply event and leaves the text in register `"`
- [ ] (commit 1) `store.reply` stubbed to return `nil, 'boom'`: the warning `quickfix-review: the reply was not saved (boom); the text is in register "` at WARN, and the text in register `"`

### Manual

- Change the author in the `store.reply` call to `'agent'` and see the first test fail on the turn list. Revert. A test cannot check that it fails against broken code.
- (you) With telescope-ui-select or dressing.nvim, put two comments on a line, run `:ReviewReply` and pick one: the `Reply: ` prompt opens and the reply lands on the picked comment. The test stub does not exercise a real picker's window and mode handling.

### Code review

- `edit.reply` reuses `pick_at_cursor`, `prompt_text` and `keep_typed`. It adds no second way to choose a comment or read text.

## Other steps

- [ ] (commit 1) Document `:ReviewReply` and `keymaps.reply`: in README.md under "Replies and approval" and the keymap list, and in `doc/quickfix-review.txt` next to `*:ReviewApprove*`, in the keymap defaults and under `*quickfix-review-replies*`.

## Do not

- Do not call `store.respond`: it writes an agent turn, so your reply would show as `Agent:` [E1].
- Do not read the comment under the cursor again after the prompt. The cursor may have moved, so the reply would land on another comment [E4].
- Do not use `vim.ui.input`. Cancel detection and the test mock both depend on `vim.fn.input` through `prompt_text` [E5] [E7].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` `M.reply(id, author, kind, text)` appends one `reply` event. It returns `'replied'`, `'missing'` when no live comment has the id, or `nil` (with a reason when one is known) when the turn is malformed or the write refused. `M.respond(id, text)` calls `M.reply(id, 'agent', 'reply', text)`. `lua/quickfix-review/reduce.lua` `valid_turn` rejects a `reply` turn only when its text is not a string or is `''`; `handlers.reply` replays each valid turn on a live comment once per eid.

**E2.** `lua/quickfix-review/store/record.lua` `M.is_approved(c)` is true only when the last turn has author `user` and kind `approve`.

**E3.** `lua/quickfix-review/store/record.lua` `M.turn_line(t)` renders a user `reply` turn as `You: <text>`. `:ReviewView` and the picker preview show it through `edit.thread_lines` in `lua/quickfix-review/edit.lua`; `lua/quickfix-review/export.lua` calls `store.turn_line`.

**E4.** `lua/quickfix-review/edit.lua` `pick_at_cursor(opts, on_pick)`, in order:
1. copies each comment on the cursor line, with its headline, before any picker opens;
2. with none, prints `opts.none` or `no_comment_message()`: `No comment on this line`, or a diff-buffer variant when the buffer shows another revision;
3. with one, calls `on_pick` at once;
4. with several, opens `vim.ui.select` titled `opts.prompt`, and a cancel calls nothing.
It says to act on `comment.id` only.

**E5.** `lua/quickfix-review/edit.lua` `prompt_text(prompt, default)` calls `vim.fn.input` and returns `text, cancelled` (`<Esc>`, `<C-c>`). `keep_typed(text)` puts text in register `"` and the input history. `edit_comment`'s save, refused, warns `the comment was not edited (<err or UNCHANGED>); the text is in register "`.

**E6.** `plugin/quickfix-review.lua` registers `ReviewApprove` calling `require('quickfix-review').approve()`. `lua/quickfix-review/init.lua` sets `M.approve = edit.approve` and maps `keymaps.approve` when set. `lua/quickfix-review/config.lua` defaults: `approve = '<leader>cA'`, `reanchor = false`, `fix = false`.

**E7.** `test/init.lua` stubs `vim.fn.input` to return `Test comment` and keeps the real one as `real_input`. `test/test_comments.lua` `review_approve` stubs `vim.ui.select` and collects messages via `capture_notify`; `with_real_prompt` feeds keys to the real prompt.

### Lists

**E8.** No Lua under `lua/` writes a user reply turn:
```sh
rg "'user', 'reply'" lua
```
→ exit 1
