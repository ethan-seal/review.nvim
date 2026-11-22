---
# quickfix-review-nvim-gerq
title: Remove the review quickfix views and jump watcher
status: completed
type: task
priority: normal
created_at: 2026-11-20T17:36:38Z
updated_at: 2026-11-22T19:48:21Z
parent: quickfix-review-nvim-4p88
blocked_by:
    - quickfix-review-nvim-kq67
    - quickfix-review-nvim-grjr
---

## Review

**Decision.** Remove the review's quickfix list and the comment preview that pops up when stepping through it with `:cnext` or `:cc`.

- Review commands leave the user's quickfix and location lists alone. `:ReviewLoad` reloads the review without switching lists.
- `auto_show` in your `setup()` call used to control that pop-up preview. Neovim ignores it with one warning.

**Rests on tests not yet written:** refreshing the trash picker after project and buffer changes.

| Situation | What you'll see |
|---|---|
| `setup()` with `auto_show` set, `true` or `false` | One WARN, `quickfix-review: auto_show is ignored: the review is no longer a quickfix list`, then setup goes on; a second `setup()` warns no more. |
| `]r`, `[r`, `:ReviewView`, or Enter in the review picker | The preview opens, and closes when you move the cursor away or leave the buffer, as today. |
| `:cd`, `'autochdir'` or a rooter plugin's `:cd`, with `:ReviewTrash` open | The picker shows the new project's trash on its next redraw, as specified in quickfix-review-nvim-grjr. |

**Breaks or can't be undone:** `:cnext`, `:cc` and Telescope's quickfix picker no longer navigate the review. `show_list()` and `delete_comment_from_qf()` are removed. `open_list()` and `<leader>co` open the review picker after quickfix-review-nvim-kq67.

The review commands switch to Telescope in quickfix-review-nvim-kq67, and `:ReviewTrash` opens a Telescope picker in quickfix-review-nvim-grjr.

**My choices, unconfirmed:** the warning text; it fires for `auto_show = false` too.

**Background.** `init.lua` installs a global cursor watcher that calls `jump.on_event('cursor')` [E1]. `jump.lua` tracks the quickfix selection to open the preview and to finish a jump into a file whose comments moved [E2]. `defer_view` postpones a list refresh during a buffer read, enter, write or `:cd`, so it cannot abort a quickfix jump [E3][E4].

## The edit

### Commit 1: Move the direct navigation preview test

Move “jump_comment float skipped when the cursor moved first” to `test/test_comments.lua`, preserving its setup and assertions. Keep the suite green. The trash and row/export tests move unchanged in quickfix-review-nvim-grjr and quickfix-review-nvim-kq67, before those beans switch their entry points.

### Commit 2: Remove quickfix views and the jump watcher

Remove remaining review quickfix creation, selection and row handlers, including `show_list()`, `delete_comment_from_qf()` and the selection on `:ReviewLoad`. Keep reload and rendering [E10]. Update the harness, README and help. Rewrite the `getqflist` comments in `storage.lua` and `store/record.lua`.

`jump.lua` keeps `close_float` and preview autocmd registration. Remove the hold state and its consumer in `on_float_event` [E5].

- Remove the global watcher, state machine and events, including the refill callback and the current-review-list check and their callers [E1][E2][E7][E10].
- Remove the `DirChanged` jump check and the pending lookup in `relocate_buffer`. Remove `read_once` and all its writers, including the wipe path through `buffer_sync.forget` [E3][E6].
- Replace both held-float tests with direct-preview closure tests for `CursorMoved` and `BufLeave`. Drop the other quickfix-specific tests, including both `auto_show = false` tests and the three reload tests [E8]. Keep the multiline preview test in `test/test_setup.lua` and check its row text in the picker suite. In `test/test_sync.lua`, keep the BufEnter and DirChanged sync and sign checks, test unchanged sync through the store callback, and cover selection in the picker suites. Remove its `show_list()` calls in this commit.

### Commit 3: Remove quickfix refill deferral

With the quickfix refill gone, remove `defer_view` and `refresh_view_later` and their callers, including the `'autowrite'` case, `store.update` and `sync.mutate_at` [E4]. Let `relocate_buffer` call `store.refresh` directly [E6]. Remove obsolete `E925` comments. Keep the trash picker's next-turn redraw from quickfix-review-nvim-grjr.

### Commit 4: Warn once on auto_show

`config.setup` drops `auto_show` from the defaults and, when the user set it, warns as above and drops it, like `log_retention_days` [E9]. Replace the remaining default check with warning tests [E8]. Remove `auto_show` from `doc/quickfix-review.txt` and `README.md`.

## Verify

### Tests

```sh
scripts/test.sh test/test_sync.lua test/test_config.lua test/test_trash.lua test/test_picker.lua test/test_setup.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 2) With user quickfix and location lists set, review commands and `:ReviewLoad` leave both lists, selection and history intact.
- [ ] (commit 2) `]r`, `[r`, `:ReviewView` and Enter in the review picker open the preview. `CursorMoved` elsewhere or `BufLeave` closes it.
- [ ] (commit 3) Change projects via global `:cd` and via `'autochdir'` with the trash picker open. The next redraw shows the new project's trash, and a stale selection cannot restore an ID in the new project.
- [ ] (commit 3) With the trash picker open, read a file whose comment shifted and write it through `'autowrite'`. Signs update, the picker stays usable, and `]r` reaches the new line.
- [ ] (commit 4) `auto_show = true` and, in a fresh Neovim, `auto_show = false` each warn once across repeated setup.

### Manual

- Revert commit 4's `notify.once` and check that the warning test fails.

### Code review

Nothing in the plugin reads a quickfix or location list:
```sh
grep -rnE "getqflist|getloclist|setloclist|setqflist|cnewer|colder|copen|lopen" lua plugin
```
→ 0 lines

`defer_view`, `E925` and `in_jump` are gone:
```sh
grep -rnE "defer_view|E925|in_jump" lua plugin
```
→ 0 lines

Only the warning names `auto_show`:
```sh
grep -rl "auto_show" lua plugin
```
→ prints `lua/quickfix-review/config.lua`

## Do not

- Keep preview closure on cursor movement and when leaving a buffer [E5].

---

## Evidence

### Code

**E1.** `init.lua` schedules `jump.on_event('cursor')` on global `CursorMoved` and `BufEnter`.

**E2.** `lua/quickfix-review/jump.lua`:
1. `cursor_check` records `last_seen` outside a finish, in a normal window with a non-quickfix buffer, with the review as the current list. With `auto_show` on, it opens the preview at the newly selected entry.
2. `handlers.relocated` schedules `finish`, which refreshes the list and may move the cursor to the comment's new line;
3. `M.pending` reads `getqflist` and `store.is_current_view`; `M.in_jump` reads `M.pending`.

**E3.** `init.lua` defers quickfix refill on `DirChanged` for `auto` or a pending jump.

**E4.** `store.lua` documents `opts.defer_view` as avoiding `E925` during a quickfix jump. `store/view.lua` uses it only to defer the quickfix refill. `buffer_sync.lua` `write_back` passes it for `'autowrite'`.

**E5.** `edit.lua` `view_comment` sends `float_opened` and closes any previous preview. In `jump.lua`, `finish` is the only writer of the `holding` state. `float_opened` records the hold in that state, and `on_float_event` consumes it in the `CursorMoved`/`BufLeave` close handler.

**E6.** `relocate_buffer` sends `relocated` or schedules `store.refresh`. `jump.pending` is the sole consumer of `read_once`. The buffer-read path, `mark_read`, `mark_loaded` and `forget` write it. `init.lua` calls the helpers, including `forget` on wipe.

**E7.** `navigate.lua` brackets `:edit` with `own_edit_begin`/`own_edit_end`. `edit.lua` registers `set_view_comment`. `init.lua` sends `seen` and installs `jump.on_refill` via `store.set_on_refill`. `store/view.lua` invokes it on quickfix refill.

**E8.** `test/test_config.lua` has separate reload cursor tests for a file loaded before setup, a file created with `BufNewFile` and written, and a file made with `:enew` and `:saveas`. The case prefixed `auto_show = false` belongs to that option's two tests. The file also checks the default.

**E9.** `lua/quickfix-review/config.lua` drops `log_retention_days`, warning through `notify.once`.

**E10.** `init.lua` `show_list`, `open_list` and successful `load_review` call `show_seen`, which calls `store.show`. `show_trash` allocates a separate list once. `store/view.lua` `refresh_view` only refills the review list. `show_seen`, quickfix buffer key setup, quickfix edit/delete and `jump.lua` use the current-review-list check.
