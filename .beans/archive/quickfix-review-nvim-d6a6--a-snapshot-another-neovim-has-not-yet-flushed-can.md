---
# quickfix-review-nvim-d6a6
title: A snapshot another Neovim has not yet flushed can be taken as saved
status: completed
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-23T23:33:51Z
updated_at: 2026-11-29T01:53:11Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-djkn
    - quickfix-review-nvim-a5sn
---

**Claim: a power cut can lose the snapshot of a comment reported saved, when another Neovim had renamed that snapshot into place but not yet flushed its folder: `snapshots.put` takes the file as saved without fsyncing its folder [E1][E2][E3][E4].**

**Found by:** the review round of quickfix-review-nvim-deq9, 2026-11-23. **If true:** after the cut the comment is listed but its snapshot is gone, so it is anchored by its lines alone. A new snapshots folder never flushed into its parent is quickfix-review-nvim-7crw's, not this.

## Evidence

### Code

**E1.** `lua/review/snapshots.lua` `put` returns the sha, with no fsync, when `uv.fs_stat` finds a regular file of the right size at the snapshot's path whose bytes match.

**E2.** `lua/review/storage.lua` `atomic_write` renames the temp over the target, then fsyncs the target's folder, as two calls another process can run between.

**E3.** The snapshot is put outside the journal lock, before the change naming it is logged:
1. `lua/review/edit.lua` builds an add's anchor with `context.anchor`, which calls `snapshots.put`, before `store.add` runs;
2. `lua/review/buffer_sync.lua` and `lua/review/navigate.lua` call `snapshots.put` themselves before the `store.update` naming the sha;
3. `lua/review/store/sync.lua` `mutate_at` takes `journal.locked` only inside the change.

### Outside

**E4.** fsync(2) (man-pages, read 2026-11-22): fsyncing a file does not ensure that the entry in the directory containing it has reached disk; that needs an explicit fsync of the directory.

## Question

Can a power cut lose a snapshot that an acknowledged add or anchor update names, with two Neovims putting the same lines, the cut landing after B's change returns and before A's folder fsync? Answer it in djkn's simulator once quickfix-review-nvim-a5sn puts snapshots through the store's fs: two stores put the same lines, A parked between `atomic_write`'s rename and its folder fsync, B's put and add run, then `S.power_loss()`; read the snapshot path after the reboot.

## Answer

Yes. An acknowledged add can name a snapshot the cut then loses. 2026-11-28, run at `ee3abed` in the simulator (`sim_fs.lua` `S.power_loss`).

**The run.** It was a throwaway probe, run with `scripts/test.sh` on 60 seeds. Store A first adds one comment alone, so the review and `snapshots/` already exist and are flushed. Then two stores put the same three lines:

```text
A  snapshots.put(L)
     atomic_write: write tmp, fsync tmp, close
     rename tmp -> snapshots/<sha>        entry visible, not flushed
   ◀── A parked here (pending: open snapshots, for fsync_dir)
B  snapshots.put(L)
     stat snapshots/<sha>: a file, right size
     read it: bytes match -> return sha   no fsync of snapshots/
B  store.add({ anchor = { sha = <sha> } })
     log.append: write, fsync              -> returns true
S.power_loss()
C  store.all() lists B's comment, anchor.sha = <sha>
C  snapshots.get(<sha>)                   open -> ENOENT on some seeds
```

| On every seed | Seen in the trace |
|---|---|
| A was parked between its rename and its folder fsync | `kill A at open snapshots: not done` |
| B's put took the file without writing it | `B stat <sha> -> ino 18`, `B open <sha> r`, and no write of its own |
| B's add returned success | asserted |
| C lists B's comment, its anchor naming the sha | asserted |

| Seeds | The `snapshots/` entry after the cut | Snapshot |
|---|---|---|
| 30 of 60 | `dir …/snapshots keeps 0 of 1 changes since its fsync`, `…/snapshots/<sha> is gone` | lost: C's `snapshots.get` opens it, `ENOENT` |
| 30 of 60 | `keeps 1 of 1 changes` | kept |

The bytes were never at risk: A fsynced the temp before the rename. Only the rename's entry in `snapshots/` was unflushed, and B's fast path neither waited for A's directory fsync nor made its own. Seed 1 replays a lost snapshot. With the snapshot gone, the comment is anchored by its stored lines alone, as the Claim says.

The fix is the task quickfix-review-nvim-im8s. Its review round found a second writer with the same hole: in the repo, `.review/snapshots/` is tracked by git, and a checkout or pull writes snapshots without fsync, so the fix also flushes the bytes of a snapshot found on disk.

## Then

- If yes: a task bean, "Fsync an existing snapshot's folder before an add names it", blocking quickfix-review-nvim-deq9.
- If no: scrap this bean, with the answer as the reason, and unblock quickfix-review-nvim-deq9.
