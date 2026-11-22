---
# quickfix-review-nvim-grjr
title: Open review trash in Telescope
status: completed
type: feature
priority: normal
created_at: 2026-11-21T14:32:26Z
updated_at: 2026-11-22T19:18:36Z
parent: quickfix-review-nvim-4p88
blocked_by:
    - quickfix-review-nvim-kkg3
---

## Review

**Decision.** `:ReviewTrash` opens a Telescope picker and updates it when the review changes.

**Rests on tests not yet written:** preserving the search and selection when a sync refreshes the picker.

| Situation | What you'll see |
|---|---|
| `:ReviewTrash` with deleted or cleared comments | The `Review trash` picker, newest first with an empty prompt. Search by path, comment text, or ID. Rows read `path:line: <time> delete\|clear <TYPE>: <body> [<id>]`. |
| Enter | Restores the selected comment and keeps the picker open with the same search. Use the usual Telescope keys to close it. |
| Empty trash | `The review trash is empty` appears without opening a window. |
| Missing Telescope with a nonempty trash | One warning, `quickfix-review: Telescope is not installed`. |

## The edit

### Commit 1: Share trash rows and the read after a sync

Extract the post-sync half of `store.trash_list()` as `store.trash_entries()`, which reads the loaded review without syncing [E2]. Extract the display rows to `trash.lua` and keep the existing view [E1]. Move the three existing trash tests from `test/test_qf_window.lua` to `test/test_trash.lua` while they still exercise quickfix.

### Commit 2: Open a Telescope trash picker

Share the lazy Telescope loading and warning with quickfix-review-nvim-kkg3. Open from `store.trash_list()` so the first load syncs. Keep its reverse journal order for an empty prompt [E2]. Enter captures the entry ID and calls the existing restore action [E3].

Give the open picker its own store change subscription alongside the signs callback [E4]. Coalesce redraws onto the next event-loop turn and read `trash_entries()` without another sync. Preserve the prompt and selected ID where possible, or select the closest remaining row. Unsubscribe on close and have queued work check that the picker is still open. Before restoring, check that the selected entry belongs to the currently resolved journal. If the project changed, refresh and let the user select from the new results [E4].

Use the existing sync triggers [E5]. Typing in the prompt does not start a journal read. After Enter, request the same redraw even if the restore was a no-op. Preserve the existing messages for an already-live or missing ID, and keep a failed restore's row if it is still in the journal [E3]. Update the moved tests for the picker, including the `?` timestamp and the absence of a comment float when browsing.

## Verify

### Tests

- [ ] (commit 2) Open `:ReviewTrash` with an existing quickfix list. The picker lists deleted and cleared comments newest first and leaves the quickfix list intact.
- [ ] (commit 2) Delete a comment from another Neovim and trigger `FocusGained` with a filtered picker open. The matching row appears on the next redraw, the prompt and selected ID survive, and the signs still refresh.
- [ ] (commit 2) Enter restores the selected ID and removes its row while keeping the prompt. A restore that races another Neovim reports the existing message and drops the stale row.
- [ ] (commit 2) Empty trash opens no picker. A nonempty trash with Telescope unavailable warns once. A sync after closing the picker does not refresh it.

### Manual

- With real Telescope, filter the trash, restore a matching entry with Enter, and confirm that the prompt stays active and the remaining matches can still be selected.

## Other steps

- [ ] (commit 2) Update the `:ReviewTrash` help and README for Telescope and the Enter action.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/init.lua` `show_trash` fills a quickfix list from `store.trash_list()` and prints the empty message before creating a list.

**E2.** `lua/quickfix-review/store.lua` `trash_list` syncs first, then walks `journal.removed()` backward and includes IDs still in the trash. `reduce.lua` appends removals in journal order and drops the old entry when its ID is restored.

**E3.** `lua/quickfix-review/init.lua` `restore_comment(id)` restores by ID and reports an already-live or missing ID. `store/sync.lua` `mutate_at` reports refused writes.

**E4.** `lua/quickfix-review/store/sync.lua` `sync` renders after a changed read, and `sync_data` counts a journal path switch as a change. `mutate_at` reads back its append and renders if dirty after releasing the lock. `store/view.lua` calls `on_change` immediately, independently of quickfix deferral. `set_on_change` replaces the single callback, and `init.lua` installs `signs.refresh_all` there.

**E5.** `lua/quickfix-review/init.lua` syncs from `FocusGained`, `CursorHold`, `BufEnter` and global or auto `DirChanged`. Store reads such as `trash_list` also sync, and `mutate_at` syncs before building events.
