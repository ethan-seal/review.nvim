---
# quickfix-review-nvim-mi0i
title: :ReviewApprove toggles approval of the comment on the cursor line
status: completed
type: feature
priority: normal
created_at: 2026-11-14T19:03:00Z
updated_at: 2026-11-16T23:43:39Z
parent: quickfix-review-nvim-fvlq
blocked_by:
    - quickfix-review-nvim-vtaz
    - quickfix-review-nvim-1p5m
---

## Review

**Decision: `:ReviewApprove` toggles approval of the comment on the cursor line: approve the agent's last reply, or withdraw.**
- A new command and a default keymap, `<leader>cA`; `keymaps = { approve = false }` leaves it unmapped, as for any keymap.
- Each run prints one word saying what it did.
- Nothing else changes: no view shows approval yet.

| Situation | What you'll see |
|---|---|
| `:ReviewApprove` on a comment whose last reply is the agent's; then again on it | `approved`; then `unapproved` |
| on a comment with no agent reply since your last turn | `no reply to approve`; nothing changes |
| several comments on the cursor line | a picker titled `Approve/unapprove which comment?`, each row `<first line of the comment> (<state>)`, the state `approved`, `awaiting approval` or `no reply`; only the chosen one changes |
| the comment is gone, its state changed while the picker was open, or the review cannot be written | the warning `quickfix-review: the approval was not changed`; nothing changes |

**Breaks or can't be undone:** nothing

**Not in this bean:** what approval is, when it may be given and how it is stored (quickfix-review-nvim-vtaz); the picker, its no-comment message and its one-comment shortcut (quickfix-review-nvim-1p5m); approval shown in the float, list and exports, `qfr.lua approved` and all docs (quickfix-review-nvim-45i7).

**My choices, unconfirmed:**
- the default keymap `<leader>cA`, free today [E4] and on by default, unlike `reanchor`;
- the three state words and their `(<state>)` form in the picker row;
- a stale or failed toggle gives one warning, `quickfix-review: the approval was not changed`.

**Background.** Commands are defined in `plugin/quickfix-review.lua`, where there is no `:ReviewApprove` [E3]; the functions they call are in `lua/quickfix-review/edit.lua`, re-exported from `lua/quickfix-review/init.lua` [E1]; keymap defaults are in `lua/quickfix-review/config.lua`.

## The edit

### Commit 1: Add :ReviewApprove to approve or unapprove the comment on the cursor line

A toggle over the store's approval: it picks a comment, decides a direction from what the user was shown, and reports the store's answer.

- **Interface**: `:ReviewApprove`, no arguments, calls `require('quickfix-review').approve()`. The function is defined in `lua/quickfix-review/edit.lua`, where the picker is a local, and `init.lua` exposes it as it does edit's other commands [E1].
- **Picking**: through `pick_at_cursor` with the title and row format in the table. A comment's state is `approved` when `store.is_approved` says so, `awaiting approval` when its last turn is the agent's, else `no reply`.
- **Direction**: from the state the comment had when the command ran, the one a picker row showed, never re-read. `approved` withdraws with `store.set_approve(id, false)`; anything else approves with `store.set_approve(id, true)`.
- **Messages**, by `vim.notify`: a written approval `approved`; a written withdrawal `unapproved`; the store's `'no_reply'` gives `no reply to approve`; every other result gives the warning in the table, at `WARN`.

### Commit 2: Map <leader>cA to :ReviewApprove by default

`approve = '<leader>cA'` joins the default keymaps and is mapped in normal mode only when set, as every keymap is [E2], with the description `Approve or unapprove the comment on current line`.

## Verify

### Tests

the :ReviewApprove tests pass.
```sh
scripts/test.sh test/test_comments.lua test/test_setup.lua
```
→ exit 0

the whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) toggle: a comment with an agent reply, `:ReviewApprove` on its line → `approved` and the comment is approved; again → `unapproved` and it is not.
- [ ] (commit 1) no reply: a comment with no agent reply → `no reply to approve`, and no event is written.
- [ ] (commit 1) picker: two comments on the line, one approved and one awaiting → the stubbed `vim.ui.select` gets the title and both rows with their states; only the chosen comment changes.
- [ ] (commit 1) stale row: the agent replies to an approved comment while the picker is open, then that row is chosen → the warning, and the comment is not approved.
- [ ] (commit 1) refused: `store.set_approve` stubbed to refuse → the warning at `WARN`, and no event is written.
- [ ] (commit 2) keymap (`test/test_setup.lua`): default setup maps `<leader>cA`; `keymaps = { approve = false }` leaves it unmapped.

### Manual

- [ ] (commit 1) Negative check: make the direction re-read the comment when the picker answers, run `scripts/test.sh test/test_comments.lua`, see the stale-row test fail, and restore it. Not a test: it shows the new test can fail.

### Code review

- The command changes approval only through `store.set_approve` and reads it only through `store.is_approved`; it writes no event itself.

## Do not

- Do not decide the direction from the comment as it is when the picker answers: a row that showed `approved` would then approve a reply the user has not read.
- Do not approve or unapprove every comment on the line at once. Ask which.

---

## Evidence

### Lists

**E1.** `lua/quickfix-review/init.lua` re-exports the edit module's commands.
```sh
grep -cF "M.edit_comment = edit.edit_comment" lua/quickfix-review/init.lua
```
→ prints `1`

**E2.** `lua/quickfix-review/init.lua` maps a keymap only when it is set.
```sh
grep -cF "if keymaps.reanchor then" lua/quickfix-review/init.lua
```
→ prints `1`

**E3.** `plugin/quickfix-review.lua` has no ReviewApprove command.
```sh
grep -c "ReviewApprove" plugin/quickfix-review.lua
```
→ prints `0`

**E4.** <leader>cA is not mapped by the plugin or named in its docs.
```sh
grep -rlF "<leader>cA" lua plugin README.md doc
```
→ 0 lines
