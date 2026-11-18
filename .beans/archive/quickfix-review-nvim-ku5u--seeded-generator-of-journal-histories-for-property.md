---
# quickfix-review-nvim-ku5u
title: Seeded generator of journal histories for property tests
status: completed
type: task
priority: normal
created_at: 2026-11-15T15:56:21Z
updated_at: 2026-11-18T02:04:38Z
parent: quickfix-review-nvim-xeal
---

## Review

**Decision: Add a test helper that builds random journal histories from a seed, so journal tests can state properties.**
- Property-based testing: a seeded generator, an oracle that computes the expected comments on its own, and a runner.
- A failing run prints its seed; `QFR_SEED=<n>` replays that one history.
- Test code only; the plugin does not change.

| Situation | What you'll see |
|---|---|
| a property fails | the test fails with `<name>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the history's steps, one per line, then the error |
| `QFR_SEED=<n> scripts/test.sh <file>` | each property in that file runs once, on seed n |
| no `QFR_SEED` | each property runs on 200 seeds |

**Breaks or can't be undone:** nothing

**Not in this bean:** the journal's properties themselves (quickfix-review-nvim-giyp; later beans add their own steps); running a step between two reads (quickfix-review-nvim-koex); shrinking a failing history (not planned).

**My choices, unconfirmed:** the variable `QFR_SEED`; 200 seeds per property; 20 steps per history; the failure message.

**Background.** No test draws random values today [E2]. A test that stands in for another Neovim appends bytes to the segment itself, as `test/test_persistence.lua` does [E3]. Comment ids come from the OS RNG (`record.new_id` in `lua/quickfix-review/store/record.lua`) [E1], so a seeded history cannot make the other Neovim's lines through the plugin's commands.

## The edit

### Commit 1: Add a seeded generator of journal histories

A generator of journal histories: from a seed, the steps another Neovim and git make to review files. New `test/gen_journal.lua`; its tests join `test/run.lua`'s list [E4].

- `gen.history(seed, opts)` → steps, each with `kind`, `by` (`'neovim'` or `'git'`), a one-line `describe` and `run()`. `opts.kinds` and `opts.length` limit them.
- Neovim kinds: append whole lines (add, edit, delete of its comments); append a torn line; complete it; seal the segment.
- Git kinds: rename a new file over the current or next segment; remove the next; create it headerless; rewrite bytes in the current one's last 256.
- Histories end with every segment headed and newline-terminated.
- `gen.oracle(events_dir)` → the comments of every complete line, sharing no state with the journal.
- `gen.check(name, fn, opts)` calls `fn(seed)` per the Review table.
- Every draw, ids included, comes from its own PRNG.

## Verify

### Tests

The generator's own tests.
```sh
scripts/test.sh test/test_gen_journal.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) the same seed gives the same history: two calls with seed 7 → the same `describe` lines, and the same file bytes after running each
- [ ] (commit 1) every kind is drawn: across 200 seeds each kind appears at least once; with `opts.kinds` limited to the Neovim kinds → no git kind
- [ ] (commit 1) every history ends complete: across 200 seeds, after the last step → every segment starts with a header and ends with a newline
- [ ] (commit 1) the oracle reads what was written: a history of only appends → `gen.oracle` lists each added comment with its last edit, and none that was deleted
- [ ] (commit 1) a failure names its seed: a property that fails only on seed 3 → the error starts `<name>: failed on seed 3 (QFR_SEED=3 replays it)` and lists that history's steps
- [ ] (commit 1) the seed variable picks the run: a property that counts its calls → 200 distinct seeds without `QFR_SEED`, one call with seed 3 under `QFR_SEED=3`

### Manual

- [ ] (commit 1) The completeness test fails on broken code: stop completing a torn line at a history's end, run `scripts/test.sh test/test_gen_journal.lua` → "every history ends complete" fails; undo. Done by hand because it checks the test, not the code.

## Do not

- Do not draw from `math.random`: the plugin or another test can use or reseed it, and the same seed would then give another history with no error.
- Do not let a step write through the plugin's `store`, `journal` or `log.append`; use `io.open` and `uv.fs_rename`. A test that wraps those modules would see the history's writes, and the bytes would depend on the plugin's state.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/record.lua` new_id builds a comment id from 8 bytes of `uv.random`, the OS RNG.

### Lists

**E2.** No file under `test` calls `math.random`.
```sh
grep -rlF "math.random" test
```
→ 0 lines

**E3.** `test/test_persistence.lua` appends to the journal file through `io.open` in two places.
```sh
grep -cF "io.open(log_file, 'ab')" test/test_persistence.lua
```
→ prints `2`

**E4.** `test/run.lua` names 19 test files in its list.
```sh
grep -c "'test/test_" test/run.lua
```
→ prints `19`
