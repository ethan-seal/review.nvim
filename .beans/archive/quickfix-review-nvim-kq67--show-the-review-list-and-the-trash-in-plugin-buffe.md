---
# quickfix-review-nvim-kq67
title: Open the review commands and keys in Telescope
status: completed
type: feature
priority: normal
created_at: 2026-11-20T17:36:37Z
updated_at: 2026-11-22T19:30:09Z
parent: quickfix-review-nvim-4p88
blocked_by:
    - quickfix-review-nvim-kkg3
---

## Review

**Decision: `:ReviewList` and `<leader>co` open the review picker with keys to edit and delete comments.**

| Situation | What you'll see |
|---|---|
| `<leader>co` or `:ReviewList` | The review picker. Without Telescope, one `quickfix-review: Telescope is not installed` warning. |
| `dd` or `<leader>cd` in normal mode | Deletes the selected comment and keeps the picker open on the next row. |
| `<leader>cm` in normal mode | Closes the picker and edits the selected comment. |
| An action on a comment already removed by another Neovim | `Comment no longer exists` [E2]. |

**Breaks or can't be undone:** The review list key now needs Telescope.

**My choices, unconfirmed:** The `:ReviewList` name and normal-mode mappings. Edit closes the picker, delete keeps it open.

The picker and its missing-Telescope warning come from quickfix-review-nvim-kkg3. The trash picker is quickfix-review-nvim-grjr. Removing the old quickfix review list and its keys is quickfix-review-nvim-gerq.

## The edit

### Commit 1: Edit and delete a comment by ID

Extract the quickfix branch's lookup and editor opening into an exported by-ID function and have the quickfix branch call it. Export `delete_one` unchanged [E2]. Move the quickfix row ID and export, approval and export, and unreadable-storage `dd` tests to `test/test_picker.lua` while the old entry points still work. The suite stays green.

### Commit 2: Open the review picker from review commands and keys

Send `open_list` to `pick()` and add `:ReviewList` as a new command reaching that picker [E1]. Map `dd` and the enabled edit and delete keys in normal mode, following the current quickfix delete mapping [E3]. Capture the selected ID before any syncing store call [E4]. Edit closes the picker before opening the editor. Delete uses the by-ID function and refreshes from `store.all()` with the same prompt and the nearest remaining row in the displayed results. Convert the moved tests and the stale `dd` sync test to the picker path. Where remaining quickfix tests called `open_list()`, use `show_list()` followed by `:copen` until quickfix-review-nvim-gerq removes that integration.

## Verify

### Tests

- [ ] (commit 2) `<leader>co` and `:ReviewList` open the picker. Without Telescope they warn once and open no window.
- [ ] (commit 2) Delete keeps the picker open and edit closes it. Both affect the selected ID after another Neovim changes the rows. A removed ID reports the existing message.
- [ ] (commit 2) With both configured action keys disabled, `dd` still deletes and neither custom action key is mapped.

### Manual

- Temporarily resolve a selection by row index and verify the reordered-review check fails.

## Other steps

- [ ] (commit 2) Document `:ReviewList`, the changed list key and the picker-local mappings.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/init.lua` `open_list` opens a quickfix list and has a configurable key. `plugin/quickfix-review.lua` and `lua/quickfix-review/commands.lua` define no `:ReviewList` command.

**E2.** `lua/quickfix-review/edit.lua` local `delete_one` prints the missing message when `store.remove` returns zero and returns silently on success. The quickfix branch of `edit_comment` reads the row ID, checks `store.get(id)`, prints the same missing message if needed, and opens the editor. The normal mapping in `init.lua` and `:ReviewEdit` call `edit_comment()` with no arguments.

**E3.** `lua/quickfix-review/init.lua` maps `dd` in the review list and adds `keymaps.delete_comment` when enabled and distinct. `config.lua` allows `false` and defaults the list, delete and edit keys to `<leader>co`, `<leader>cd` and `<leader>cm`.

**E4.** `lua/quickfix-review/edit.lua` reads the row before calls that can rerender the list. `store.lua` `get` and `all` sync first, and `all` returns `store/view.lua`'s comments in creation order.
