---
# quickfix-review-nvim-jpfl
title: Finish comments so a load replays only the open review
status: scrapped
type: feature
priority: normal
created_at: 2026-11-19T20:43:17Z
updated_at: 2026-11-20T16:33:37Z
---

## Review

**Decision: a new finish command takes listed comments out of the review and records the state it leaves.**
- A compaction point in the event stream: a load starts at the latest base or checkpoint that verifies.
- Finished comments leave every Neovim; history stays.
- `/rv-done` finishes what it exported instead of clearing; nothing else changes.
- Rejected: moving finished files elsewhere (git applies another branch's appends at the moved path [E10]), and a checkpoint file (local, untracked [E3]).

| Situation | What you'll see |
|---|---|
| `qfr.lua finish <id>...` | Those comments leave the review, in open Neovims at their next sync; stderr `Finished 3 comments`; exit 0 |
| An id that is not open | stderr `quickfix-review: not finishing <id>: no comment with that id`; the rest finish; exit 0 |
| A comment added between `/rv-done`'s export and finish | Stays open |
| `qfr.lua finish` with no id | Usage on stderr; exit 2 |

**Breaks or can't be undone:** a new event kind. An older version skips it [E5]: finished comments show as open after its full load, gone after a later checkpoint.

**Not in this bean:** a revision token on export (not planned); checkpoint removal (being drafted); finishing, listing or reopening from Neovim (not planned).

**My choices, unconfirmed:**
- The name `finish`, ids as arguments; an id not open warns, not fails.
- Finished comments skip the trash: `:ReviewRestore` can't reach them.
- The finish event holds the ids and open comments, not finished text.
- `/rv-done` runs `finish` on the exported ids (none: skipped) in place of `clear`.

**Terms:**
- **base**: the state a finish leaves, recorded in its event as a checkpoint at its segment's header end, just before the finish line. Code: none yet.

**Background**: `/rv-done` exports, then clears [E9]; every event stays in the journal [E1], and a load without a valid checkpoint replays them all [E2].

## The edit

### Commit 1: Add a finish event that takes comments out of the review

The finish event is a reducer op that drops the open comments it lists, and `qfr.lua finish` is the command that writes it.
- **Reducer** (`reduce.lua`): op `finish` with `ids`; each open id leaves `comments` and the index, not into the trash; an id that is not open is ignored (Rule 3). `STATE_VERSION` is unchanged.
- **Store**: `store.finish(ids)` builds the event through `sync.mutate_at` [E6] from the ids open at that moment, and returns the ids finished and the ids skipped.
- **CLI**: `finish <id>...` in `cli.main`, its USAGE and the header comment [E7]; it prints the table's messages.

### Commit 2: Carry a base in the finish event and load from it

The finish now seals the active segment and starts the next one with its finish event, which carries a base.
- **Writing**: `store.finish` runs its own step under `journal.locked`, since `mutate_at` seals only after appending [E6]: sync; seal as `seal_if_due` does, whatever the size, without its checkpoint; append the finish. It carries a base, encoded as `checkpoint.encode` does, only when the read-back sits at the new segment's header end with every sealed hash known (Rule 1); otherwise the finish goes in without one.
- **Loading**, in `journal.replay`: a segment whose first two lines (a short read) are its header and a finish with a base is a candidate, newest first. A candidate is read whole once; its base is checked as `checkpoint.decode` and `checkpoint.verify` check a checkpoint, against that one read, which `reader.new` then parses [E4] (Rule 2). The later of the first verified base and the newest valid checkpoint wins. With `checkpoints` nil, bases are skipped [E2].
- A reader started at a base keeps verify's sealed hashes, so later checkpoints are written.

## Why it holds

**Property:** after every load and every sync, the open comments are those a replay from segment 1 gives.

```
branch A: segment 3 holds c1, c2; finish c1 -> seal 3 (size S, hash H); segment 4 = header, finish{base: c2}
branch B: from before the finish, appends add c3 to segment 3
merge:    segment 3 = c1, c2, c3 (union); larger than S
load:     base in 4 records 3 as {S, H}: rejected -> older start
          -> ... add c3 ... finish c1 -> open: c2, c3
(B also sealed 3 and wrote its own 4: the union holds both 4s, segment 3 differs from S, H: rejected the same way)
```

- **Rule 1, the base is the fold through its finish line.** It is built under the lock after the sync and the seal's read-back: the state of segments 1..n less the finished ids, which is the state after the finish line it sits before; its hashes are of those bytes.
- **Rule 2, a base is used only as a checkpoint would be, from one read.** It is decoded from the read whose prefix verify checks and `reader.new` parses, and verify checks every earlier segment's size and hash; a merge or checkout that grew, replaced or rewrote one, or the base's own segment, rejects it.
- **Rule 3, the finish also applies in order.** It drops open ids and ignores the rest, so a Neovim reading on, a full replay and a load from the base (which replays its own finish, Rule 2, as a no-op) agree.

**Not covered:** a rewrite of a sealed segment that keeps its stat identity, which a running Neovim does not notice (as today); a later add, restore or import of a finished id, which makes it open again, as for an id pruned from the trash.

## Verify

### Tests

`scripts/test.sh test/test_finish.lua` → exit 0

`scripts/test.sh` → exit 0

- [ ] (commit 1) with a comment added after the export, finish the two exported ids and one unknown: the two are gone from `export`, the added one stays, stderr names the unknown id and says `Finished 2 comments`, exit 0
- [ ] (commit 1) finish with no id: usage on stderr, exit 2
- [ ] (commit 1) a second Neovim drops the finished comments at its next sync
- [ ] (commit 2) property: with `test/gen_journal.lua`'s opt-in kinds `finish` (Neovim) and `merge_into_sealed` (git appends lines to a sealed segment or the base's segment), and the oracle folding finish as forgetting the id (not as delete, which blocks a re-add), after every step a load equals the oracle and a full load [E8]
- [ ] (commit 2) a checkout replacing the base's segment between the short read and the whole read (`test_helper.rewrite_before`): the load equals a full load
- [ ] (commit 2) a load after a finish hands the sink no event of a segment before the finish's; after it, `:ReviewSave` writes a checkpoint the next load uses

### Manual

- Negative check: decode the base from the short read instead; the rewrite test fails.
- (you) Run `/rv-done` on a review, then open Neovim: only comments added after the export are left, and `.reviews/done/` has the Markdown and JSON as before.

### Code review

- Each rule holds in the finished code.

## Other steps

- [ ] (commit 2) Put the property and the three rules in a comment by the finish write and by the start choice in `journal.replay`.
- [ ] (commit 2) `docs/journal.md`: add finish events and bases under Events, replacing "No checkpoint events in segments"; add `finish` to the qfr.lua list in `README.md`.
- [ ] Outside this repo: in `~/.claude/commands/rv-done.sh`, replace `qfr.lua clear` with `qfr.lua finish $(jq -r '.[].id' "${BASENAME}.json")`, skipped when the export is `[]`; reword "to clear the review" in `~/.claude/commands/rv.md`.

## Do not

- Do not start a replay with `checkpoints` nil at a base: the legacy import check and adopt need every raw event [E2].
- Do not decode the base from any read but the one verify checks: a checkout between two reads pairs one branch's base with another's finish (Rule 2).
- Do not move finished comments to the trash: they would count against `TRASH_KEEP` and push real deletions out of it.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` M.clear appends one `clear` event holding every live comment.

**E2.** `lua/quickfix-review/store/journal.lua` M.replay starts at the newest checkpoint `checkpoint.load` accepts, else segment 1. Its callers with `checkpoints` nil, which replay from segment 1:
1. M.load with opts.full;
2. `lua/quickfix-review/store/migrate.lua` legacy_review (the legacy import) and moved_to_repo;
3. `lua/quickfix-review/store/adopt.lua`.

**E3.** `lua/quickfix-review/store/location.lua` M.repo_location puts checkpoints under `local/`, which ignores itself (M.ensure_tmp); `events/` is outside it.

**E4.** `lua/quickfix-review/store/checkpoint.lua` M.load runs M.decode (format, journal, position, hashes, state), then M.verify: one read of the segment, its prefix hash checked on it, then every earlier segment's size and hash; it returns the sealed entries and that read.

**E5.** `lua/quickfix-review/reduce.lua` M.apply returns `'unknown op'` and leaves the state unchanged for an op with no handler.

**E6.** `lua/quickfix-review/store/journal.lua` M.seal_if_due, under the lock after a sync, in order:
1. returns false when the active segment is smaller than `segment_max_bytes`;
2. writes the segment's `.refs`;
3. creates segment n+1 holding only its header, or goes on when it exists (`segment.create` returns `'exists'`);
4. reads on (`M.read_tail`), which hashes segment n as it moves on;
5. returns false on a stale or (warning) misplaced read-back; else writes a checkpoint, ignoring its result, and returns true.

`lua/quickfix-review/store/sync.lua` M.mutate_at calls build() under the lock after a sync; with events, it appends them, reads back, and calls `seal_if_due` only after a successful append.

**E7.** `lua/quickfix-review/cli.lua` M.main returns 2 after printing USAGE for an unknown command or argument count; every message goes to stderr.

**E8.** `test/gen_journal.lua` has opt-in step kinds (`rewrite_back`), and M.oracle folds add, update and delete without the plugin.

### Outside

**E9.** `~/.claude/commands/rv-done.sh` (read 2026-11-19) runs `qfr.lua export` into a JSON file, then `qfr.lua clear`, then archives the Markdown and JSON.

**E10.** git 2.56: a merge applies one branch's append to a file the other branch moved, at its new path.
```sh scratch-repo
printf 'a\n' > s; git add s; git commit -qm a; git checkout -qb b
printf 'b\n' >> s; git commit -qam b; git checkout -q main
mkdir d; git mv s d/s; git commit -qm mv
git merge -q b -m m; cat d/s
```
```expect
a
b
```


## Scrapped (2026-11-20)

The user dropped the replay base, and without it `finish` does what `clear` does. Replaced by two smaller beans: remove the trash limit, and make `qfr.lua clear` remove only the comments `/rv-done` exported.
