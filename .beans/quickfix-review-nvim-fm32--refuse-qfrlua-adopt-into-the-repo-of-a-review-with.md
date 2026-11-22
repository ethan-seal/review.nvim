---
# quickfix-review-nvim-fm32
title: Refuse qfr.lua adopt into the repo of a review with comments on Git-ignored files
status: todo
type: bug
priority: normal
created_at: 2026-11-19T21:10:43Z
updated_at: 2026-11-22T01:40:33Z
parent: quickfix-review-nvim-jto9
blocked_by:
    - quickfix-review-nvim-tsfm
    - quickfix-review-nvim-25nl
---

## Review

**Symptom**: `qfr.lua adopt` into a repo copies a comment on `.env`, its lines and the file, into the committed `.quickfix-review/`.

**Decision: adopt into a review stored in the repo refuses a review with any comment on a file git ignores or outside the repo.**
- A secret leaking into version control. Skipping only the snapshot would still commit the commented lines, which the review saves with each comment [E1][E2].
- No comment's lines or snapshot reach `.quickfix-review/`. Deleted comments count: their lines are copied too [E1].
- Nothing else changes; `scripts/adopt-stdpath.lua` reports a failed adopt [E5][E6].

| Situation | What you'll see |
|---|---|
| a comment, live or deleted, on such a file | exit 1; `Not adopting <dir>: it has comments on <rel path>: git ignores it, and its snapshot would be committed in .quickfix-review/snapshots (and <n> more files)`; outside the repo or git failing: worded as when adding such a comment |
| a damaged line in the old review | exit 1; `Not adopting <dir>: <segment> has a damaged event, whose file can't be checked` |
| no such comment | adopted as today |

**Breaks or can't be undone:** nothing

**Not in this bean:** `location.committable` and its messages (quickfix-review-nvim-tsfm, quickfix-review-nvim-25nl); unused snapshots (quickfix-review-nvim-rl68); adopting such a review minus those comments, removing committed snapshots: not planned.

**My choices, unconfirmed:** refusing, not skipping the snapshot; deleted comments, git failing and damaged events refuse; naming the first file, then a count.

**Root cause**: adopt copies every segment and every hex-named file in the old `snapshots/`, never asking whether a comment's file may be committed [E1].

**Reproduction**:
1. Outside git, comment on `.env`: `SECRET_TOKEN=hunter2`.
2. In a repo ignoring `.env`, `qfr.lua adopt <that dir>` → exit 0.
3. `grep -rl hunter2 .quickfix-review` → 2 files, segment and snapshot, both in `git add -A -n`.

**Expected**: exit 1, the table's message, no segment or snapshot kept.

## The edit

### Commit 1: Pin that adopt into a repo copies a review of files git commits

Tests only, in `test/test_storage_dir.lua`, passing before and after commit 3: see Verify.

### Commit 2: Delete the staging dir in one place when adopt fails

In `M.adopt` (`lua/quickfix-review/store/adopt.lua`), everything from creating `staging` up to the rename moves into one local function returning `ok, reason`; on false the caller deletes `staging` once and returns the reason. The marker-restoring part of `abandon` stays where it is. No behaviour changes; the existing adopt tests pass unchanged.

### Commit 3: Refuse adopting into the repo a review with comments on Git-ignored files

A check, when `loc.in_repo`, on the staged segments after they are copied and before the `rebase` append: every comment the staged journal names is on a file `location.committable` (tsfm) says yes to. It returns its reason through commit 2's function.

- It parses each staged segment's bytes with `log.parse` [E8] and collects the filename of every record an `add`, `restore`, `import`, `delete` or `clear` event carries [E7] (rule Every record). It does not use `journal.replay`'s records, which skip `delete` and `clear` records and can miss a skipped line on a retry [E3][E8].
- Each filename is resolved with `record.resolve_filename` against `loc.root` and the staged `rebase` events' roots plus `old_root`'s [E4]; git answers by pattern for a file the tree lacks [E9]. An absolute name no rebase moves is asked about as is, so it is refused as outside.
- Rule Fails closed refuses with the damaged-event message.
- The reason is `it has comments on ` followed by 25nl commit 1's text for the first refused file in sorted path order, then ` (and <n> more files)` when n > 0. `cli.lua` adds `Not adopting <dir>: ` [E5].
- Git runs under both locks, once per distinct file. Adopt is a one-shot command, so the wait this adds for other writers is accepted, unlike tsfm's add.

## Why it holds

**The property**: after an adopt into a review in the repo, every comment a copied event names is on a file git would commit.

- **Every record**: every event that carries a comment's filename is read, `delete` and `clear` included, so a comment that is deleted, pruned from the trash, or whose `add` git dropped is still checked.
- **Same bytes**: the check parses the staged copies, the bytes renamed in; a rewrite of an in-repo source by git or another writer cannot change what was checked.
- **Fails closed**: a non-empty line after the header that does not decode, bytes after the last newline, a record whose filename is not a string, or an event naming an id no collected record has, refuses: its file can't be known.

**Not covered**: the target's ignore rules changing after git answers, as for tsfm's add; a committable symlink to an ignored file, a gap in tsfm's `committable`.

## Verify

### Tests

The storage-dir and CLI tests pass.
```sh
scripts/test.sh test/test_storage_dir.lua test/test_cli.lua
```
→ exit 0

The whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

Repos are built with `git_in`; old reviews in stdpath, as `make_plain` builds them.

- [ ] (commit 1) committable files: an old review with a relative comment on an untracked file and an absolute one under the old root (planted as the remap test plants it), adopted into a repo → both comments adopted, at the new root.
- [ ] (commit 3) ignored: a comment on `.env`, the repo's `.gitignore` lists it → adopt returns false with the table's reason; the old dir's bytes unchanged, and no segment or snapshot under the repo's `.quickfix-review/`.
- [ ] (commit 3) deleted and pruned: the `.env` comment deleted, then more than `TRASH_KEEP` other comments deleted after it → still refused.
- [ ] (commit 3) outside, and git failing: a comment on an absolute file outside the old root → refused with the outside reason; `check-ignore` stubbed to exit 128 → refused with git's error.
- [ ] (commit 3) damaged: a torn `add` on `.env` left mid-segment by a later append, and separately a `delete` whose `add` was removed from the segment → each refused with the damaged-event message.

### Manual

- [ ] (commit 3) Drop the check locally and run `scripts/test.sh test/test_storage_dir.lua` → the ignored test fails; restore it. A temporary edit to the code under test.

### Code review

- Each rule in Why it holds holds in the finished code.
- The existing adopt tests in `test/test_storage_dir.lua` and `test/test_cli.lua` pass unchanged.

## Other steps

- [ ] (commit 3) A comment by the check with the property and the three rules.
- [ ] (commit 3) `doc/quickfix-review.txt` under `quickfix-review-qfr-adopt`: adopt into a repo refuses a review with comments on files git ignores or outside the repo.

## Do not

- Do not check `old.events` and then copy it (rule Same bytes): git can rewrite an in-repo source between the two reads.
- Do not add `delete` and `clear` records to `reduce.event_ids`: `store/migrate.lua` reads its records too [E3].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` `M.adopt`, under both locks, in order:
1. `refusal(loc, old)`, which checks only the target's review and `journal.inspect`;
2. `journal.replay(old.events, nil)`, used for `old_root`;
3. copies each segment of `info.segs` with `copy_file` into a staging dir;
4. appends a `rebase` event to the last staged segment when `old_root` found a root;
5. renames the staging dir to `loc.events`;
6. `copy_snapshots`, which copies every hex-named file the target lacks.

**E2.** The commented lines are logged:
1. `lua/quickfix-review/context.lua` `anchor` returns the commented lines and up to two either side; given no `pre`, it puts the whole buffer through `snapshots.put`;
2. `lua/quickfix-review/store.lua` `add` logs the whole record, anchor included, as the `add` event's `comment`.

**E3.** `lua/quickfix-review/reduce.lua` `event_ids` appends to `records` only the records `add`, `restore` and `import` events carry; `lua/quickfix-review/store/migrate.lua` reads the `records` a replay returns.

**E4.** `lua/quickfix-review/store/record.lua` `resolve_filename` joins a relative name to `root`, moves an absolute one under a rebase root to under `root`, and leaves any other absolute one as it is.

**E5.** `lua/quickfix-review/cli.lua` `adopt` prints `Not adopting <dir>: <reason>` to stderr and returns 1 when `store/adopt.lua` refuses.

**E6.** `scripts/adopt-stdpath.lua` prints `adopt FAILED: <message>` for an adopt that exits non-zero and exits 1.

**E7.** `lua/quickfix-review/store.lua` `remove_if` logs `delete` events with the whole record as `comment`, and `clear` logs every live record as `comments`.

**E8.** `lua/quickfix-review/log.lua` `parse`, per line after the header:
1. a line that decodes to an event is returned in `events`;
2. an empty line is skipped silently;
3. any other line is skipped with a warning, once per line number in the caller's `seen`;
4. bytes after the last newline are not consumed, and `offset` ends before them.

### Outside

**E9.** git 2.56: check-ignore exits 0 for an ignored path that does not exist.
```sh scratch-repo
echo .env > .gitignore
git check-ignore -q .env
```
→ exit 0
