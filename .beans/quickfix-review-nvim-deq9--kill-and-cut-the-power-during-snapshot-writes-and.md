---
# quickfix-review-nvim-deq9
title: Kill and cut the power during snapshot writes and adopt in the simulator
status: todo
type: task
priority: normal
created_at: 2026-11-23T23:10:27Z
updated_at: 2026-11-28T04:29:25Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-a5sn
    - quickfix-review-nvim-koc9
    - quickfix-review-nvim-djkn
    - quickfix-review-nvim-d6a6
    - quickfix-review-nvim-gbg3
    - quickfix-review-nvim-sctl
---

## Review

**Decision: The seeded crash tests also kill Neovim, or cut its power, while it saves a snapshot or adopts a review, then check what is left.**

- Crash safety of saving a snapshot and of `qfr.lua adopt`.
- Tests only: you see no change in use.
- After any kill or cut: no snapshot is left half-saved; the project holds its old review, none, or all of the adopted one; the old review is unchanged. After a cut, a comment you were told was saved still has its snapshot, and an adopt reported done keeps its comments.

| Situation | What you'll see |
|---|---|
| A crash test finds a half-saved or missing snapshot, or a partly adopted review | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, the kill or cut among them, then the check that failed. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the snapshots an adopt killed after its rename never copied, not planned; the temp-file sweep under crashes, not planned; the kill (quickfix-review-nvim-jd7b) and the power cut (quickfix-review-nvim-djkn) themselves; a snapshot copied in place by adopt outside Git, quickfix-review-nvim-gbg3; an unflushed snapshot taken as saved, quickfix-review-nvim-d6a6.

**My choices, unconfirmed:** the adopt properties are `killed adopt` and `power loss adopt`, in `test/test_sim_adopt.lua`; the snapshot checks join `killed store` and `power loss`; a second adopt after the crash finishes the job or is refused for the adopted review.

**Background.** No simulated test puts a snapshot [E6]. `snapshots.put` writes a temp, fsyncs it, renames it into place and fsyncs the folder [E3]; a comment's add puts its snapshot before the change is logged [E4]. Adopt copies into a staging folder, renames it over the project's events folder, then copies snapshots [E2]; rl68 narrows that copy to the named snapshots and fm32 adds a check after the segment copies. A killed actor runs no more code [E5].

## The edit

### Commit 1: Snapshots in the killed-store and power-loss runs

In the `test/test_sim_kill.lua` and `test/test_sim_power.lua` runs, each add first puts seeded lines, which may repeat across stores, and names their sha in its anchor, as `context.anchor` does. After the kill or cut, two checks in `test/sim_check.lua`, shared by both, read the simulator's bytes:

- every file in a snapshots folder named by 64 hex digits hashes to its name;
- every acknowledged add whose anchor has a sha finds that snapshot, holding its lines.

The comment by `S.kill` listing the byte writes a store makes gains snapshot temps.

### Commit 2: Adopt under kills and power cuts

`killed adopt` and `power loss adopt`, in `test/test_sim_adopt.lua`. Per seed: an old flat review in the simulator, with snapshots and sometimes absolute filenames under its root, so the rebase is appended; a per-project target, flat or in the repo, sometimes holding an empty journal; an adopting store killed or cut at a seeded call; then a second store adopts. In-repo runs stub `location.committable` (quickfix-review-nvim-tsfm) to commit every file. Afterwards:

- the target holds its old journal, none, or the old review's segments byte for byte, the last plus the rebase when one is appended; after the second adopt, the latter;
- the old review's files are unchanged, its lock files aside [E1][E5];
- every snapshot in the target hashes to its name (the shared check);
- after a cut, an adopt reported done kept its journal and every snapshot it copied without a warning.

A dead adopt's `events.adopt-<pid>` and `events.replaced-<pid>` are ignored. Coverage: mid segment copy, the staging rename, the empty journal moved aside, between the rename and the removal of the set-aside journal, the in-repo marker move, mid snapshot copy. The `S.kill` comment gains adopt's byte writes.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_adopt.lua test/test_sim_kill.lua test/test_sim_power.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Over the default seeds, kills and cuts land mid snapshot-temp write and between its rename and fsync; every check holds; one seed run twice → the same trace.
- [ ] (commit 2) Over the default seeds, kills and cuts reach every listed coverage point; every check holds; one seed run twice → the same trace.
- [ ] (commit 2) A forced failure → the message in the table, with the steps listing the kill or cut.

### Manual

- [ ] (commit 1) Drop the fsync of the temp in `storage.atomic_write` locally → `power loss` fails on a lost or torn snapshot; restore it.
- [ ] (commit 2) Rename staging into place before its copies are fsynced, locally → `power loss adopt` fails; restore it.

## Other steps

- [ ] (commit 2) A comment by each new property stating what it checks, as the existing properties have.

## Do not

- Do not weaken a check, or the simulated disk, when a seed fails on today's code: that is a plugin bug. Stop the bean as blocked with the seed and steps, so its fix is filed first.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` header: the old dir is only read, except for the lock files its own writers take; `M.adopt` takes the old review's lock with `lock.with_lock` inside the target's.

**E2.** `lua/quickfix-review/store/adopt.lua` `M.adopt`, under both locks, in order:
1. copies each segment into a staging folder with `copy_file`, which fsyncs each copy;
2. appends a `rebase` event to the last staged segment when an old root is found;
3. in the repo, moves `events/.gitattributes` into the staging folder, or creates one there;
4. fsyncs the staging folder;
5. moves an empty journal aside, or removes an empty events folder;
6. renames the staging folder to the events folder and fsyncs its parent;
7. removes the set-aside journal;
8. copies the snapshots with `copy_snapshots`, which fsyncs the folder after; a failure there only warns, and adopt returns true.

**E3.** `lua/quickfix-review/storage.lua` `atomic_write` writes and fsyncs a temp, renames it over the target, then fsyncs the target's folder.

**E4.** `lua/quickfix-review/context.lua` `anchor` calls `snapshots.put` and returns its sha in the anchor; `lua/quickfix-review/edit.lua` builds the add's record with it before `store.add`.

**E5.** `test/sim_fs.lua` `S.kill`: the scheduler never resumes a killed actor, so none of its code runs again, no release or removal included.

### Lists

**E6.** No simulated test in `test/` calls `snapshots.put`.
```sh
rg -c "snapshots\.put" test -g 'test_sim_*.lua'
```
→ exit 1
