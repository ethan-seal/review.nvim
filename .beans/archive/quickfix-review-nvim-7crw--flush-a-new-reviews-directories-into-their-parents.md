---
# quickfix-review-nvim-7crw
title: Flush a new review's directories into their parents
status: completed
type: bug
priority: normal
created_at: 2026-11-22T21:01:14Z
updated_at: 2026-11-28T04:41:46Z
parent: quickfix-review-nvim-dl1m
---

## Review

**Symptom**: If the power cuts out soon after the first comment in a new project, the whole review can be gone, though the add reported it saved.

**Decision: When the plugin creates a review's folders, it writes each new folder to disk before saving the first comment into it.**

- Today the new `.quickfix-review` folder may not be on disk yet when the add says it saved, so a power cut can erase it and every comment inside it.
- After the fix, a comment reported saved in a new project survives a power cut.
- Later comments save as they do today; the only new flushes are for folders the plugin has to create.

| Situation | What you'll see |
|---|---|
| Power cut after the first comment in a new project, then Neovim reopened | The comment is listed. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the folders `qfr.lua adopt` makes, not planned; the lock's temporary mkdir folder, which holds nothing durable, not planned; the simulated power-loss test that covers this, quickfix-review-nvim-djkn.

**My choices, unconfirmed:** none.

**Root cause**: a first comment's add takes a snapshot before the store's change [E5]. `snapshots.put` makes `snapshots/`, and with it `.quickfix-review`, through `vim.fn.mkdir` [E4], then `local/` and `local/tmp` through `segment.ensure_dir`, which flushes nothing it makes [E1]. The writes after that flush only folders inside the review: the seeded markers flush `local/` and `events/`, the snapshot `snapshots/` and `local/tmp`, segment 1 `events/`, `.quickfix-review/` and `local/tmp` [E2][E6]. Nothing flushes the repo root, which holds the entry of `.quickfix-review`. A directory entry is durable only once its directory is fsynced [E7]:

```text
snapshots.put   mkdir -p .quickfix-review/snapshots; ensure_dir local/tmp; seed .gitignore; snapshot
change          ensure_dir events; seed .gitattributes; segment 1; append, fsync -> "added"
power cut       repo root never fsynced: .quickfix-review may vanish, and all under it
```

**Reproduction**: none on a real disk yet. Recording the directories fsynced through `vim.uv` during a first anchored add in a fresh Git repo shows no fsync of the repo root.

**Expected**: every review folder the plugin creates is fsynced into its parent before the add returns.

## The edit

### Commit 1: Make the snapshots folder through segment.ensure_dir

`snapshots.put` makes its directory through `segment.ensure_dir` instead of `vim.fn.mkdir`, on the disk fs as now; its `Could not create <dir>` error stays the same. Nothing else changes.

### Commit 2: Flush the directories a review is made of

`segment.ensure_dir` makes durable each directory it creates: it finds the first ancestor that already exists, calls `fs.mkdirp`, then fsyncs the parent of each directory it created, from that ancestor down, through `segment.fsync_dir` [E3]. A directory that already exists costs nothing, as today. Its callers stay unchanged.

## Verify

### Tests

```sh
scripts/test.sh test/test_durability.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 2) In a new `test/test_durability.lua`, run from `test/run.lua`: `ensure_dir` of `a/b/c` under an existing root, through an fs that records calls → after the mkdirs, fsyncs of the root, `a` and `b`; of an existing directory → no mkdir and no fsync.
- [ ] (commit 2) A first anchored add in a fresh Git repo on disk, recording the directories fsynced through `vim.uv` → the repo root is fsynced after `.quickfix-review` exists, before the add returns.

### Manual

- [ ] (commit 2) Remove the new fsyncs. Both tests fail.

## Do not

- Do not fsync only the deepest directory's parent: the entry that vanishes is the topmost new one, in a directory that existed before.
- Do not record only the store's fs in the add test: `snapshots.put` writes through `file.disk`, where the first folders are made.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/segment.lua` `ensure_dir` returns at once for an existing directory, else calls `fs.mkdirp`, with no fsync.

**E2.** `lua/quickfix-review/store/segment.lua` `create_file` fsyncs the created file's directory; `create` then fsyncs that directory's parent and its `tmp_dir`.

**E3.** `lua/quickfix-review/store/segment.lua` `fsync_dir` opens a directory, fsyncs it and closes it, ignoring a failure.

**E4.** `lua/quickfix-review/snapshots.lua` `put` makes a missing snapshots directory with `vim.fn.mkdir(dir, 'p')`, then calls `location.ensure_tmp` and writes the snapshot with `storage.atomic_write`.

**E5.** `lua/quickfix-review/edit.lua` builds a new comment's add with `context.anchor`, which calls `snapshots.put` before `store.add` runs.

**E6.** `lua/quickfix-review/storage.lua` `atomic_write` fsyncs the target's directory and its `tmp_dir`.

### Outside

**E7.** fsync(2) (man-pages, read 2026-11-22): fsyncing a file does not ensure that the entry in the directory containing it has reached disk; that needs an explicit fsync of the directory.
