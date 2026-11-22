---
# quickfix-review-nvim-r3g7
title: Remove native quickfix jump watching
status: scrapped
type: task
priority: normal
created_at: 2026-11-18T17:50:30Z
updated_at: 2026-11-20T17:40:23Z
---

## Review

**Decision: `:cc` and `:cnext` on the review list stop opening the comment preview and stop moving the cursor.**

- No more moving your cursor to the comment's new line after its file changed: `:cc`, `:cnext` or Enter in the quickfix window behaves as on any other list.
- `]r`, `[r` and `:ReviewView` still show the comment preview, and it still closes when you move away.
- After `:cd`, the review list refreshes just after the command instead of during it.

| Situation | What you'll see |
|---|---|
| Use `:cc` or `:cnext` while the review list is current | Neovim jumps to the line the comment was on when the list was built, even if the file has changed since. No preview opens and the cursor is not moved again. |
| Open a preview with `:ReviewView`, `]r` or `[r` | The preview opens and closes when you move the cursor away or leave the buffer. |
| `:cc`, `:cnext` or Enter in the quickfix window opens a file, saves through 'autowrite', or changes directory (for example with 'autochdir' or a rooter plugin) | Neovim opens the file without an error, and the review list refreshes after it returns. |

**Breaks or can't be undone:** `auto_show` no longer does anything. Leaving it in your config won't cause an error.

**Not in this bean:** removing the review list from Telescope and from `]r`/`[r` (quickfix-review-nvim-kkg3).

**My choices, unconfirmed:** `:ReviewView` still works from a quickfix row; `auto_show` is dropped silently, with no notice; the list refresh after any `:cd` waits until the command returns.

**Background.** `init.lua` installs a global cursor and buffer watcher that calls `jump.on_event('cursor')` [E1]. `jump.lua` keeps the last seen quickfix selection, opens the preview when it changes, and moves the cursor after a relocating read [E2]. The same selection decides whether a `:cd` is inside a jump, so its refill can wait [E3].

## The edit

### Commit 1: Refresh the review list after every :cd, not during it

The `DirChanged` handler in `init.lua` always passes `defer_view = true` and stops calling `jump.in_jump`: once commit 2 removes the selection, a `:cd` inside a jump cannot be told from any other [E3]. Rewrite the `global` half of the test in `test/test_sync.lua` [E5].

### Commit 2: Remove the native quickfix jump watcher

`jump.lua` becomes the preview's close handler only: `close_float` and the `float_opened` registration that `edit.lua` calls [E7].

- Remove the global watcher [E1] and the jump state machine: `last_seen`, the states and the hold, `cursor_check`, `finish`, `pending`, `in_jump`, `set_view_comment`, and the `seen`, `refill`, `relocated` and `own_edit_*` events [E2][E3].
- Remove their callers: `show_seen`'s event, `store.set_on_refill`, `navigate.lua`'s `own_edit` bracket, `edit.lua`'s `set_view_comment` call, and `relocate_buffer`'s pending lookup, moved-comment loop and `read_once` with `mark_read`/`mark_loaded` [E4][E8].
- `relocate_buffer` still schedules `store.refresh` when this buffer's comments moved; a comment another Neovim moved reaches the list through the sync's deferred refill [E4].
- Drop `auto_show` from the defaults, `doc/quickfix-review.txt` and `README.md`, including the native-jump preview paragraph [E6][E9].
- Delete the state-machine tests and the `auto_show` tests [E6][E10].

## Verify

### Tests

The affected tests pass.
```sh
scripts/test.sh test/test_qf_window.lua test/test_setup.lua test/test_sync.lua test/test_config.lua
```
→ exit 0

The whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) `DirChanged` `global` → the list is not refilled during the event and is refilled after it [E5].
- [ ] (commit 2) `:cc` and `:cnext` with the review list current, including a row whose file shifts on read → no preview, cursor stays on the line the jump chose.
- [ ] (commit 2) `:ReviewView`, `]r` and `[r` → previews open; moving away or leaving the buffer closes them.
- [ ] (commit 2) Keep the native jump tests with 'autochdir', a `:cd` from `BufEnter`, and 'autowrite' → no `E925`, and the list shows the current comments after the jump.
- [ ] (commit 2) Setup with `auto_show = false` or `true` → no error, and `:cnext` opens no preview.

### Manual

- Temporarily reattach the global watcher and check that the "no preview" test fails. Restore the removal afterward.

## Do not

- Do not leave the `DirChanged` refill immediate for `global`: a rooter plugin's `:cd` from the jump's `BufEnter` would then abort the jump with `E925` [E3].

## Evidence

### Code

**E1.** `lua/quickfix-review/init.lua` installs a `CursorMoved`/`BufEnter` autocmd with no pattern or buffer, whose callback schedules `jump.on_event('cursor')`.

**E2.** `lua/quickfix-review/jump.lua`:
1. `cursor_check` records the selection in `last_seen` and, with `auto_show` on, opens the preview when it changed and the cursor is on the selected row.
2. `handlers.relocated` schedules `finish`, which refills the list and moves the cursor to the comment's new line.
3. `handlers.float_opened` attaches one `CursorMoved`/`BufLeave` close handler per preview; its hold is set only in the `holding` state, which only `finish` enters.

**E3.** `lua/quickfix-review/jump.lua` `M.in_jump` is true only through `is_finishing` or `M.pending`, which returns nil without `last_seen`; the `DirChanged` handler in `lua/quickfix-review/init.lua` defers its refill only for `auto` or when `jump.in_jump` is true, and its comment says a refill during a jump aborts it with E925.

**E4.** `lua/quickfix-review/buffer_sync.lua` `relocate_buffer`, in order:
1. syncs with `store.all({ defer_view = true })`, which refills later when the sync found a change;
2. relocates this buffer's comments;
3. looks up the pending jump item unless `jump.state()` is `own_jump`, and checks whether its comment moved elsewhere;
4. returns when nothing relocated;
5. sends `relocated` when an item is pending, else schedules `store.refresh` when this buffer's comments moved.

**E5.** `test/test_sync.lua` "DirChanged from autochdir refills the list after the event, :cd at once" asserts a `global` refill during the event.

**E6.** `lua/quickfix-review/jump.lua` `cursor_check` is the only code that reads `auto_show`; `test/test_config.lua` checks its default and has two `auto_show = false` tests.

**E7.** `lua/quickfix-review/edit.lua` `view_comment` sends `float_opened` to `jump.on_event`, and the module calls `jump.set_view_comment` when loaded.

**E8.** `lua/quickfix-review/buffer_sync.lua` `read_once` is read only to compute the `fresh` argument of `jump.pending`; `mark_read` and `mark_loaded` only fill it.

**E9.** `lua/quickfix-review/config.lua` `setup` merges user options with `vim.tbl_deep_extend`, so an option missing from the defaults is accepted.

**E10.** `test/test_qf_window.lua` has `jump:` tests that call `jump.state`, `jump.in_jump`, `jump.pending` or the `own_edit` events.


## Reasons for Scrapping

Superseded by quickfix-review-nvim-gerq, which removes the jump watcher, the postponed refreshes and `auto_show` (with a one-time warning) once quickfix-review-nvim-kq67 moves the review off quickfix lists.
