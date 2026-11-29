---
# quickfix-review-nvim-im8s
title: Fsync an existing snapshot and its folder before an add names it
status: completed
type: bug
priority: normal
created_at: 2026-11-29T01:49:00Z
updated_at: 2026-11-29T03:18:32Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-d6a6
---

## Review

**Symptom**: After a power cut, a comment you were told was saved can stop following its lines through later edits, when another Neovim, or a git pull, had just written the same version of the file.

**Decision: A comment naming an already saved copy of the file is reported saved only once that copy is on disk.**
- A durability bug: a power cut could erase a saved copy, or its contents, that another program had written but not yet forced to disk, while the comment naming it survived.
- After the fix, a comment reported saved keeps its copy through a power cut, whoever wrote that copy first.
- Nothing else changes; the one extra wait for the disk happens when that version was already saved, on adding a comment, saving a file or re-anchoring a comment.

| Situation | What you'll see |
|---|---|
| Two Neovims comment on the same version of a file, the power cuts out, Neovim reopened | Both comments are listed, each following its lines through later edits as before the cut |

**Breaks or can't be undone:** nothing.

**Not in this bean:** a new snapshots folder never flushed into its parent, quickfix-review-nvim-7crw; the kill and power-cut properties over snapshot writes, quickfix-review-nvim-deq9.

**My choices, unconfirmed:** none.

**Background**: `snapshots.put` takes a file already at the snapshot's name, of the right size and bytes, as saved and returns its sha, flushing nothing [E1][E5]. Adds, saves and re-anchors put the snapshot before the change naming its sha [E3]. In the repo, `.review/snapshots/` is tracked by git, so a checkout or pull also writes snapshots, without fsync [E7][E4].

**Root cause**: the answer of quickfix-review-nvim-d6a6 ran it in the simulator:

```text
A  put(L): fsync tmp, rename tmp -> snapshots/<sha>    [E2]
B  put(L): stat + read snapshots/<sha>: match -> sha   [E1]
B  add naming <sha> -> true
   power cut
A  (never ran) fsync snapshots/                        [E2]
```

Nothing had flushed the rename's entry in `snapshots/`, so the cut may drop it [E6]; on 30 of 60 seeds it did, while the add survived. A snapshot git wrote can lose its bytes the same way.

## The edit

### Commit 1: Flush an existing snapshot before returning its sha

`snapshots.put`'s path for a snapshot already on disk opens the file it matched, fsyncs it and closes it, then fsyncs the snapshots folder, `segment.fsync_dir(dir, fs)`, all through the store's fs, before it returns the sha (Rules D1, D2). A failed open or fsync of the file falls through to the write path, which rewrites it. The write path and `snapshots.get` are untouched.

## Why it holds

**Property.** When `snapshots.put` returns a sha, the snapshot's name in `snapshots/` survives a power cut, with bytes that hash to it.

- **Rule D1, an fsync flushes the inode, not one process's changes** [E6]. The fast path's folder fsync comes after its stat saw the name, so it flushes the entry whoever made it: another Neovim's rename, adopt's link or git's create.
- **Rule D2, the fast path flushes the bytes it read** before the folder, so they hold whether or not their writer fsynced them.

**Not covered:** a snapshot name that is a symlink, whose target's entry in its own folder is not flushed; a failed folder fsync, which `segment.fsync_dir` ignores.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_power.lua test/test_snapshots.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) `test/test_sim_power.lua`, power loss: an unflushed snapshot another store renamed into place: the review and `snapshots/` made and flushed by an earlier add; A parked at its folder open between its rename and its folder fsync; B puts the same lines, its add naming the sha returns success; then the power is cut → over 60 seeds, store C lists B's comment, its anchor naming the sha, and `snapshots.get(sha)` returns the lines on every seed.
- [ ] (commit 1) `test/test_sim_power.lua`, power loss: a snapshot written without fsync: `S.bind` of the review, then the snapshot written at its name with no fsync, as git writes it; a store puts the same lines and adds; then the power is cut → `snapshots.get(sha)` returns the lines on every seed.

### Manual

- [ ] Remove the new folder fsync: the first test fails, `snapshots.get` returning nil on some seeds. Remove the new file fsync: the second fails.

## Other steps

- [ ] (commit 1) Put the property and Rules D1 and D2 in a comment by the fast path in `snapshots.put`.

## Do not

- Do not flush only when this Neovim wrote the snapshot: the unflushed rename or bytes are another program's, which this one cannot see (Rule D1).

---

## Evidence

### Code

**E1.** `snapshots.lua` `put` returns the sha, with no fsync, when `fs.stat` finds a regular file of the right size at the snapshot's path whose bytes match.

**E2.** `storage.lua` `atomic_write` fsyncs the temp, renames it over the target, then fsyncs the target's folder in a separate call.

**E3.** `edit.lua` (through `context.anchor`), `buffer_sync.lua` and `navigate.lua` call `snapshots.put` before the change naming the sha, outside the journal lock.

**E4.** `store/location.lua` lays an in-repo review out with `events/` and `snapshots/` tracked by git.

### Lists

**E5.** `snapshots.lua` flushes no folder: `grep -c 'fsync_dir' lua/review/snapshots.lua` → prints `0`, after prints `1`

### Outside

**E6.** fsync(2) (man-pages, read 2026-11-22): fsync transfers all modified in-core data of the file the descriptor refers to; fsyncing a file does not ensure that the entry in the directory containing it has reached disk, which needs an explicit fsync of the directory.

**E7.** git-config(1) `core.fsync` (man page, read 2026-11-28): its components are objects, packs, pack metadata, the commit graph, the index and references; none covers working-tree files.
