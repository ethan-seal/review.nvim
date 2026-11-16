---
# quickfix-review-nvim-1p5m
title: Share the cursor-line comment picker between delete and edit
status: completed
type: task
priority: normal
created_at: 2026-11-14T16:24:29Z
updated_at: 2026-11-16T23:06:19Z
parent: quickfix-review-nvim-fvlq
---

## Review

**Decision: delete and edit on the cursor line ask "which comment?" through one shared picker that later commands reuse.**
- A refactor (extract function): two copies of one pick-a-comment flow become one.
- What delete and edit show and do does not change.
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| delete on a line with no comment | `No comments found in <file>:<line>`, or in a diff buffer that hides a comment `No comment on this line (diff buffer shows another revision)` |
| edit on a line with no comment | `No comment on this line`, or the same diff-buffer message |
| delete or edit on a line with one comment | it acts on that comment straight away, with no picker |
| delete or edit on a line with several comments | a picker titled `Delete which comment?` or `Edit which comment?`, one row per comment showing the first line of its headline; cancelling does nothing |

**Breaks or can't be undone:** nothing

**Not in this bean:** the commands that reuse the picker: `:ReviewApprove` (quickfix-review-nvim-mi0i) and `:ReviewFix` (quickfix-review-nvim-b841).

**My choices, unconfirmed:** none

**Background.** In `lua/quickfix-review/edit.lua`, `delete_at_cursor` and the cursor branch of `M.edit_comment` each run the same flow over the comments on the cursor line [E1], differing only in the picker's title [E3], the message for no comment [E2] and what they do with the choice. The two commands above would add a third and a fourth copy.

## The edit

### Commit 1: Test the titles and rows of the delete and edit comment pickers

The existing tests cover every row of the table except two things the pickers show: no test reads a picker's title [E5], and none gives a picker a comment with a multi-line body. Add both to `test/test_comments.lua`, for delete and for edit, passing against the code as it is.

### Commit 2: Share the cursor-line comment picker between delete and edit

One function that owns "which comment on the cursor line?": none, one or several.

- **Interface**: a local `pick_at_cursor(opts, on_pick)` in `lua/quickfix-review/edit.lua`, the name quickfix-review-nvim-mi0i and quickfix-review-nvim-b841 call it by; their functions live in the same file. `opts.prompt` is the picker's title. `opts.format_item` is optional and gives a comment's row, by default the first line of its headline. `opts.none` is optional and gives the message for no comment, by default the one edit prints today [E2]. `on_pick` is called at most once, with the comment and its headline as read before any picker opened.
- **Behaviour**: no comment prints the message; one comment calls `on_pick` at once; several ask with `vim.ui.select`, and a cancel calls nothing.
- **Hooks in** at `delete_at_cursor`, which passes its own no-comment message [E2], and at the cursor branch of `M.edit_comment`. Both keep acting on the comment by id. The quickfix branch of `M.edit_comment`, the range form of `M.delete_comment` and `M.view_comment` stay untouched.

## Verify

### Tests

the delete and edit picker tests pass.
```sh
scripts/test.sh test/test_sync.lua test/test_comments.lua
```
→ exit 0

the whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) picker titles: two comments on the cursor line, delete, then edit → the pickers are titled `Delete which comment?` and `Edit which comment?`.
- [ ] (commit 1) picker rows: a comment whose body has two lines, on a line with a second comment → its row in each picker is its first line only.

Commit 2 adds no tests. The first three rows of the table are covered by tests that exist [E6], and they and commit 1's tests pass unchanged after it.

### Manual

- [ ] (commit 2) Negative check: change the title `delete_at_cursor` passes, run `scripts/test.sh test/test_comments.lua`, see the picker-titles test fail, and restore it. Not a test: it shows the new test can fail.

### Code review

`lua/quickfix-review/edit.lua` calls vim.ui.select on cursor-line matches once, where it calls it twice today [E4].
```sh
grep -cF "vim.ui.select(matches" lua/quickfix-review/edit.lua
```
→ prints `1`

- `delete_at_cursor` and `M.edit_comment` hold no none/one/several branching of their own.

## Do not

- Do not look the comments up again by cursor line inside the picker's callback. `vim.ui.select` may answer after the review has changed, so act on the id read before it opened.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/edit.lua` `delete_at_cursor` and the cursor branch of `M.edit_comment` each:
1. copy the fields they need (the id and headline; edit also the body and kind) from every comment `comments_on_line()` returns;
2. print a message when there are none;
3. act on a single match without asking;
4. otherwise call `vim.ui.select` with a `format_item` that returns the first line of the headline, and act on the choice unless it is nil.

**E2.** `lua/quickfix-review/edit.lua` for no match, `M.edit_comment` prints `no_comment_message()` (`DIFF_MISS` in a diff buffer that hides a comment, else `No comment on this line`); `delete_at_cursor` prints `DIFF_MISS` in the same case, else `No comments found in <file>:<line>`.

### Lists

**E3.** `lua/quickfix-review/edit.lua` has exactly two cursor-line picker titles.
```sh
grep -oF -e "'Delete which comment?'" -e "'Edit which comment?'" lua/quickfix-review/edit.lua
```
```expect
'Delete which comment?'
'Edit which comment?'
```

**E4.** `lua/quickfix-review/edit.lua` calls vim.ui.select on the match list twice.
```sh
grep -cF "vim.ui.select(matches" lua/quickfix-review/edit.lua
```
→ prints `2`

**E5.** `test/test_comments.lua` never reads a picker's prompt.
```sh
grep -c "opts.prompt" test/test_comments.lua
```
→ prints `0`

**E6.** `test/test_sync.lua` checks the delete-with-no-comment message.
```sh
grep -cF "match('^No comments found')" test/test_sync.lua
```
→ prints `1`
