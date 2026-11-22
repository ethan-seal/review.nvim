---
# quickfix-review-nvim-7crw
title: Flush a new review's directories into their parents
status: todo
type: bug
priority: normal
created_at: 2026-11-22T21:01:14Z
updated_at: 2026-11-22T21:03:52Z
---

## Review

**Symptom**: If the power cuts out soon after the first comment in a new project, the whole review can be gone, though the add reported it saved.

**Decision: When the plugin creates a review's folders, it writes each new folder to disk before saving the first comment into it.**

- Today the new `.quickfix-review` folder is never written into the folder holding it, so a power cut can erase it and every comment inside it.
- After the fix, a comment reported saved in a new project survives a power cut.
- A project that already has a review is untouched, and later comments save exactly as they do today.

| Situation | What you'll see |
|---|---|
| Power cut after the first comment in a new project, then Neovim reopened | The comment is listed. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the folders `qfr.lua adopt` makes, not planned; the simulated power-loss test that covers this, quickfix-review-nvim-djkn.

**My choices, unconfirmed:** none.

**Root cause**: a first comment's add takes a snapshot before the store's change [E5]; `snapshots.put` makes `snapshots/`, and with it `.quickfix-review`, through `vim.fn.mkdir` [E4]. `segment.ensure_dir` then makes `local`, `local/tmp` and `events`, flushing none [E1]. The seeded markers and the first segment flush `local/`, `events/`, `local/tmp` and `.quickfix-review/` [E2], but nothing flushes the repo root, which holds the entry of `.quickfix-review` (for a review in `stdpath('data')`, the folder holding the topmost new one). A directory entry is durable only once its directory is fsynced [E6]:

```text
first add   snapshots.put: mkdir -p .quickfix-review/snapshots          (no fsync of the repo root)
            change: ensure_dir local, local/tmp, events; markers; segment 1; fsync of the folders inside
            append: write, fsync -> "added"
power cut   repo root never fsynced: .quickfix-review may vanish, and all under it
```

**Reproduction**: none on a real disk yet (on ext4 the journal likely commits the mkdir with a later fsync; unverified). Recording which directories are fsynced during a first anchored add in a fresh repo shows no fsync of the repo root.

**Expected**: every review folder the plugin creates is fsynced into its parent before the add returns.

## The edit

### Commit 1: Flush the directories a review is made of

`segment.ensure_dir` becomes the one way a review's folders are made: it finds the first ancestor that already exists, calls `fs.mkdirp`, then fsyncs the parent of each directory it created, from that ancestor down, through `segment.fsync_dir` [E3]. A directory that already exists costs nothing, as today. `snapshots.put` makes its directory through `segment.ensure_dir` instead of `vim.fn.mkdir`, on the disk fs as now.

## Verify

### Tests

```sh
scripts/test.sh test/test_sealing.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) `ensure_dir` of `a/b/c` under an existing root, through an fs that records calls → after the mkdirs, fsyncs of the root, `a` and `b`; of an existing directory → no mkdir and no fsync.
- [ ] (commit 1) A first anchored add in a fresh repo on disk, recording which directories are fsynced → the repo root is fsynced after `.quickfix-review` exists, before the add returns.

### Manual

- [ ] (commit 1) Remove the new fsyncs. Both tests fail.

## Do not

- Do not fsync only the deepest directory's parent: the entry that vanishes is the topmost new one, in a directory that existed before.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/segment.lua` `ensure_dir` returns at once for an existing directory, else calls `fs.mkdirp`, with no fsync.

**E2.** `lua/quickfix-review/store/segment.lua` `create_file` fsyncs the created file's directory; `create` then fsyncs that directory's parent and its `tmp_dir`.

**E3.** `lua/quickfix-review/store/segment.lua` `fsync_dir` opens a directory, fsyncs it and closes it, ignoring a failure.

**E4.** `lua/quickfix-review/snapshots.lua` `put` makes a missing snapshots directory with `vim.fn.mkdir(dir, 'p')`.

**E5.** `lua/quickfix-review/edit.lua` builds a new comment's add with `context.anchor`, which calls `snapshots.put` before `store.add` runs.

### Outside

**E6.** fsync(2) (man-pages, read 2026-11-22): fsyncing a file does not ensure that the entry in the directory containing it has reached disk; that needs an explicit fsync of the directory.
