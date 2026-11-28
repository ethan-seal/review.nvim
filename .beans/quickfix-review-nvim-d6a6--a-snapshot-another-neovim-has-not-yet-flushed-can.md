---
# quickfix-review-nvim-d6a6
title: A snapshot another Neovim has not yet flushed can be taken as saved
status: todo
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-23T23:33:51Z
updated_at: 2026-11-28T21:14:41Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-djkn
    - quickfix-review-nvim-a5sn
---

**Claim: a power cut can lose the snapshot of a comment reported saved, when another Neovim had renamed that snapshot into place but not yet flushed its folder: `snapshots.put` takes the file as saved without fsyncing its folder [E1][E2][E3][E4].**

**Found by:** the review round of quickfix-review-nvim-deq9, 2026-11-23. **If true:** after the cut the comment is listed but its snapshot is gone, so it is anchored by its lines alone. A new snapshots folder never flushed into its parent is quickfix-review-nvim-7crw's, not this.

## Evidence

### Code

**E1.** `lua/quickfix-review/snapshots.lua` `put` returns the sha, with no fsync, when `uv.fs_stat` finds a regular file of the right size at the snapshot's path whose bytes match.

**E2.** `lua/quickfix-review/storage.lua` `atomic_write` renames the temp over the target, then fsyncs the target's folder, as two calls another process can run between.

**E3.** The snapshot is put outside the journal lock, before the change naming it is logged:
1. `lua/quickfix-review/edit.lua` builds an add's anchor with `context.anchor`, which calls `snapshots.put`, before `store.add` runs;
2. `lua/quickfix-review/buffer_sync.lua` and `lua/quickfix-review/navigate.lua` call `snapshots.put` themselves before the `store.update` naming the sha;
3. `lua/quickfix-review/store/sync.lua` `mutate_at` takes `journal.locked` only inside the change.

### Outside

**E4.** fsync(2) (man-pages, read 2026-11-22): fsyncing a file does not ensure that the entry in the directory containing it has reached disk; that needs an explicit fsync of the directory.

## Question

Can a power cut lose a snapshot that an acknowledged add or anchor update names, with two Neovims putting the same lines, the cut landing after B's change returns and before A's folder fsync? Answer it in djkn's simulator once quickfix-review-nvim-a5sn puts snapshots through the store's fs: two stores put the same lines, A parked between `atomic_write`'s rename and its folder fsync, B's put and add run, then `S.power_loss()`; read the snapshot path after the reboot.

## Answer

## Then

- If yes: a task bean, "Fsync an existing snapshot's folder before an add names it", blocking quickfix-review-nvim-deq9.
- If no: scrap this bean, with the answer as the reason, and unblock quickfix-review-nvim-deq9.
