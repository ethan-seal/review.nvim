---
# quickfix-review-nvim-4dx6
title: Move the generated journal properties onto the simulator
status: completed
type: feature
priority: normal
created_at: 2026-11-18T17:40:07Z
updated_at: 2026-11-22T17:42:25Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-y4uh
    - quickfix-review-nvim-9h0e
---

## Review

**Decision: Run the randomized comment-storage tests on in-memory copies of the comment files, through the plugin's real saving code.**
- Comments are added, edited, and updated with changes from other Neovims by the plugin's own code. Edits by git or other tools, and restarts, are replayed from the same seed number.
- Outside edits may hit any older comment file the plugin no longer adds to, anywhere in it. A test confirms that an edit landed in the part this Neovim had already loaded.
- Tests only: nothing a user sees changes.

| Situation | What you'll see |
|---|---|
| A randomized storage test fails | `<name>: failed on seed <n> (QFR_SEED=<n> replays it)`, the operations run in order, and the comments expected and found. |

**Rests on tests not yet written:** every write to an in-memory copy marks that file as changed, even when its size stays the same.

**Breaks or can't be undone:** nothing.

**Not in this bean:** comparing every field of each comment, and drawing comment kinds from config (quickfix-review-nvim-9h0e); comments following their lines through git checkouts (quickfix-review-nvim-o6wk); the two randomized tests that loading matches today's and that a file loads whole or not at all, which keep real files. In-memory comment files and the saving code on them: quickfix-review-nvim-wpiv and quickfix-review-nvim-y4uh.

**My choices, unconfirmed:** the file `test/test_sim_journal.lua`.

**Background.** `test/gen_journal.lua` (`history`) writes a Neovim's bytes itself and predicts which segment it appends to, except for `complete` [E1]. Its `rewrite_tail` edits the file's last 256 bytes [E2], but the reader checks the 256 before its position, the end of its last complete line [E3], so an edit can land in bytes not yet read. The `races` property skips steps on a segment with a successor, and `rewrite_back` never targets one, both predating quickfix-review-nvim-wuij [E4]; a sync now reloads when a sealed segment's stat changes [E5]. `replay_of_read` takes a sealed segment's bytes from its path's last read [E6].

## The edit

### Commit 1: Move the generated journal properties into test/test_sim_journal.lua

Move the five generated properties of [E7] other than `same as today` and `whole or nothing`, and their private helpers, into `test/test_sim_journal.lua`, registered in `test/run.lua`. Leave `same as today` and `whole or nothing` in `test/test_reader.lua`. The moved properties still run on disk through `gen_journal` in this commit.

### Commit 2: Run the generated journal properties on the simulator

The moved properties drive the simulator of quickfix-review-nvim-wpiv and quickfix-review-nvim-y4uh. Generated adds, updates, deletes and syncs run through the production store; an outside editor applies `gen_journal`'s git steps to the same simulated files, taking each step's segment from the simulated directory when it runs (Rule 1).

- Drop both sealed-segment rules [E4]: any step may touch a segment that has a successor.
- Every simulated write gives the file a new change time (Rule 2).
- A targeted rewrite captures the reader position and writes in one scheduler step, changes at least one byte to a different value [E2], and asserts that it reached its region (Rule 2).
- The sync oracle and the restart oracle follow Rule 1, folding bytes written to a scratch directory, as `replay_of_read` does [E6].
- A failure prints the simulator's trace of operations.
- Keep `gen_journal`'s Neovim steps: every history opens with one and the two on-disk properties use them. Keep `gen.check`, `gen.rng`, `gen.oracle` and the real-process tests.

## Why it holds

**Property.** After a sync that does not reload, a store's comments are those of the bytes its reader accepted, through its position. After every actor stops and a restart, they are those of the final files. Each targeted rewrite lands in the region it was aimed at.

- **Rule 1, accepted bytes only.** The expected comments come from `gen.oracle`, never the production parser or reducer. For a sync it folds, per segment, bytes that reader itself read: a sealed segment's from its own move-on read, the current segment's assembled per stretch from its own reads of its inode whose bytes match that stretch. Another store's read of the path, or `log.read`'s, can hold bytes this reader never accepted [E6]. The outside editor keeps the segments contiguous and each before the last headed: only then do `gen.oracle` and the reader fold the same files.
- **Rule 2, rewrite coverage.** A target region is measured from the reader position in the same scheduler step as the write, never from the file's end [E3]. A sealed segment's rewrite is seen by the next sync's stat comparison [E5], which needs a new change time on every simulated write.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_journal.lua test/test_gen_journal.lua test/test_reader.lua test/test_sealing.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) The five moved properties → pass on disk, unchanged.
- [ ] (commit 2) After each sync that does not reload → the store's comments equal the oracle of its accepted reads, also when the other store read a rewritten file since.
- [ ] (commit 2) A headed successor visible at the locked sync stays through the add → the add goes in the last segment.
- [ ] (commit 2) After every actor stops, a restart agrees with the oracle for the final journal. A rewrite behind the tail followed by a headed successor makes the old reader return `stale` at move-on, then the store settles on the rewritten journal.
- [ ] (commit 2) A same-size in-place simulated write → the path's stat identity changes. Git rewrites or replaces a sealed segment → the next sync reloads and the comments settle on the final files.
- [ ] (commit 2) Over the seed range, each region (inside the tail, behind it, a sealed segment) is rewritten at least once. `QFR_SEED=<n>` replays a failure with the same trace and assertion.

### Manual

- [ ] Temporarily bypass the stretch check in `move_on_step` [E3]. Replay a seed that rewrites behind the tail and verify the stale-move-on assertion fails. Restore the guard.

### Code review

- Each rule holds in the finished code; the oracle never calls the production parser or reducer.

## Other steps

- [ ] (commit 2) Put the property and the rules in a comment above the simulated properties.

## Do not

- Take a segment's expected bytes from the latest read of its path: another store may have read a rewrite that this reader has yet to accept (Rule 1).
- Measure a rewrite target from the file's end: with a torn last line the reader sits before it, and the edit lands in bytes not yet read (Rule 2).
- Let the simulated clock stand still across writes: a same-size rewrite of a sealed segment then keeps its stat and no sync sees it (Rule 2).

---

## Evidence

### Code

**E1.** `test/gen_journal.lua` `history` moves the generated Neovim writer to the next headed segment before each Neovim step; `make.complete` still appends to the segment its torn line started in.

**E2.** `test/gen_journal.lua` `make.rewrite_tail` picks positions after the header within the last `TAIL` (256, copied from `reader.TAIL_BYTES`) bytes of the file. It may write nothing, and may write a byte equal to the one there.

**E3.** `lua/quickfix-review/store/reader.lua`: a reader's offset is the byte after its last complete line; `matches` compares the `TAIL_BYTES` before it; `rest_step` checks only that tail, and `move_on_step` also checks every stretch.

**E4.** `test/test_reader.lua` the `races` property skips every step but `seal` that names segment n once segment n+1 exists; `test/gen_journal.lua` `applies` allows `rewrite_back` only while no next segment exists. Both cite quickfix-review-nvim-wuij.

**E5.** `lua/quickfix-review/store/reader.lua` `sealed_changed`, run before a read's first step, makes `read` return `'stale'` when a sealed segment's `file.id` (device, inode, size, mtime and ctime to the nanosecond) differs from the one recorded, none was recorded, or the file is missing; `lua/quickfix-review/store/sync.lua` `sync_data` reloads on it, and a seal leaves the reload to the next sync.

**E6.** `test/test_reader.lua` `recorder` keys reads by path and inode, each read to the end overlaying the last; `replay_of_read` writes the bytes to a scratch directory, taking a sealed segment's inode from the last read to the end of its path and the current segment's from the reader.

### Lists

**E7.** The `gen.check` properties of `test/test_reader.lua` and `test/test_sealing.lua`.
```sh
grep -ho "gen.check('[^']*'" test/test_reader.lua test/test_sealing.lua | sort
```
```expect
gen.check('it settles'
gen.check('no append behind'
gen.check('no needless reload'
gen.check('races'
gen.check('rewrite back'
gen.check('same as today'
gen.check('whole or nothing'
```
