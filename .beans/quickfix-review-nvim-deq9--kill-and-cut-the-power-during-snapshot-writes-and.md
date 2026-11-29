---
# quickfix-review-nvim-deq9
title: Kill and cut the power during snapshot writes and adopt in the simulator
status: todo
type: task
priority: normal
created_at: 2026-11-23T23:10:27Z
updated_at: 2026-11-29T02:00:19Z
parent: quickfix-review-nvim-r0oe
blocked_by:
    - quickfix-review-nvim-a5sn
    - quickfix-review-nvim-koc9
    - quickfix-review-nvim-djkn
    - quickfix-review-nvim-d6a6
    - quickfix-review-nvim-gbg3
    - quickfix-review-nvim-sctl
    - quickfix-review-nvim-b14i
    - quickfix-review-nvim-im8s
    - quickfix-review-nvim-73vo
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

**Not in this bean:** the snapshots an adopt killed after its rename never copied, not planned; the folders a killed adopt leaves that a second adopt does not remove, not planned; the temp-file sweep under crashes, not planned; adopt through the store's fs, quickfix-review-nvim-koc9; an existing snapshot flushed before an add names it, quickfix-review-nvim-im8s; the rule for a seed that fails on today's code, quickfix-review-nvim-73vo.

**My choices, unconfirmed:** the adopt properties are `killed adopt` and `power loss adopt`, in `test/test_sim_adopt.lua`; the snapshot checks join `killed store` and `power loss`; a second adopt after the crash finishes the job or is refused for the adopted review.

**Background.** No seeded crash property puts a snapshot [E6]. `snapshots.put` writes a temp, fsyncs it, renames it into place and fsyncs the folder [E3], or takes a matching file already there [E7]; a comment's add puts its snapshot before the change is logged [E4]. Adopt copies into a staging folder, renames it over the project's events folder, then copies snapshots [E2]. A killed actor runs no more code [E5].

## The edit

### Commit 1: Share the sim tests' add and acknowledged-add check

Behaviour-preserving. The add closure and the acknowledged-add check of `test/test_sim_kill.lua` and `test/test_sim_power.lua` [E9] move into `test/sim_check.lua` as `add(S, ctx, abs, name, body)` and `check_acked(S, ctx)`; both tests call them, their traces and errors unchanged byte for byte.

### Commit 2: Snapshots in the killed-store and power-loss runs

`check.add`, at a valid line so the anchor is kept, first puts seeded lines, which may repeat across stores, and names their sha in its anchor, as `context.anchor` does, recording the sha with the acknowledged body. After the kill or cut, reading the simulator's bytes:

- every file in a snapshots folder named by 64 hex digits hashes to its name (a new shared check);
- in `check.check_acked`, every acknowledged add whose anchor has a sha finds that snapshot, holding its lines as `snapshots.get` returns them (canonical form, not a plain join).

The comment by `S.kill` listing the byte writes a store makes gains snapshot temps.

### Commit 3: Give a simulated store its review

`S.new_store` takes an optional review location, defaulting to today's `M.LOC`, so a store can work on a per-project location, flat or in the repo, as `location.resolve` gives one [E8]. `sim_check`'s lock helpers take the location they read. Existing runs are unchanged.

### Commit 4: Adopt under kills and power cuts

`killed adopt` and `power loss adopt`, in `test/test_sim_adopt.lua`,. Per seed: an old flat review with snapshots in its root's per-project dir, sometimes with absolute filenames under that root, so a rebase is appended; a per-project target store (commit 3), flat or in the repo, sometimes holding an empty journal; an adopt killed or cut at a seeded call; then a second adopt. In-repo runs stub `location.committable` (called by fm32's check) to commit every file. Afterwards:

- the target holds its old journal, none, or the old segments byte for byte, plus the appended `rebase`; after the second adopt, the latter;
- the old review's files are unchanged, its lock files aside [E1][E5];
- every snapshot in the target hashes to its name;
- after a cut, an adopt reported done without a warning kept its journal and snapshots.

The `S.kill` comment gains adopt's byte writes.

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

- [ ] (commit 1) Every default seed of `killed store` and `power loss` → the same trace as before the move.
- [ ] (commit 2) Over the default seeds, kills and cuts land mid snapshot-temp write and between its rename and fsync; every check holds; one seed run twice → the same trace.
- [ ] (commit 3) A store given a per-project location → its adds land under that location's events folder; a store given none → under `M.LOC`'s.
- [ ] (commit 4) Over the default seeds, kills and cuts land mid segment copy, at the staging rename, at the empty journal's move aside, between the rename and the set-aside journal's removal, at the in-repo marker move, and mid snapshot copy; every check holds; one seed run twice → the same trace.
- [ ] (commit 4) A forced failure → the message in the table, with the steps listing the kill or cut.

### Manual

- [ ] Drop the fsync of the temp in `storage.atomic_write` locally → `power loss` fails on a lost or torn snapshot; restore it.
- [ ] Rename staging into place before its copies are fsynced, locally → `power loss adopt` fails; restore it.

## Other steps

- [ ] (commit 4) A comment by each new property stating what it checks, as the existing properties have.

---

## Evidence

### Code

**E1.** `lua/review/store/adopt.lua` `M.adopt`, for a flat old review: the old dir is only read, except for the lock files its own writers take.

**E2.** `lua/review/store/adopt.lua` `M.adopt`, under both locks, in order:
1. copies each segment into a staging folder with `copy_file`, which fsyncs each copy;
2. appends a `rebase` event to the last staged segment when an old root is found;
3. in the repo, moves `events/.gitattributes` into the staging folder, or creates one there;
4. fsyncs the staging folder;
5. moves an empty journal aside, or removes an empty events folder;
6. renames the staging folder to the events folder and fsyncs its parent;
7. removes the set-aside journal;
8. copies the snapshots with `copy_snapshots`, which fsyncs the folder after; a failure there only warns, and adopt returns true.

**E3.** `lua/review/storage.lua` `atomic_write` writes and fsyncs a temp, renames it over the target, then fsyncs the target's folder.

**E4.** `lua/review/context.lua` `anchor`, when no `pre` is given, calls `snapshots.put` and returns its sha in the anchor; `lua/review/edit.lua` builds the add's record with it before `store.add`.

**E5.** `test/sim_fs.lua` `S.kill`: the scheduler never resumes a killed actor, so none of its code runs again, no release or removal included.

**E6.** `test_sim_kill.lua` and `test_sim_power.lua`: their seeded properties add comments with no anchor, so they put no snapshot.

**E7.** `snapshots.lua` `put` returns the sha without writing when a regular file of the right size and bytes is already at the snapshot's path.

**E8.** `test/sim_fs.lua` `S.new_store` gives every store the review `M.LOC`, an in-repo location with no `per_project` or `root`, which only `location.resolve` sets; `store/adopt.lua` `M.adopt` refuses a target without `per_project`.

**E9.** `test_sim_kill.lua` and `test_sim_power.lua` each define the same `add` closure (trace, `store.add` with no anchor, the body pushed onto `ctx.acked`) and the same check that every acknowledged body is among `check.oracle(S)`'s.
