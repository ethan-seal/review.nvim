---
# quickfix-review-nvim-wpiv
title: Replay a reader race from a seed
status: completed
type: feature
priority: normal
created_at: 2026-11-18T17:40:07Z
updated_at: 2026-11-22T16:14:12Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-xqhy
---

## Review

**Decision: Reproduce, from one seed, a review file replaced on disk (as git does) while the plugin loads comments from it.**

- A change to the plugin's tests only: you see no change in use.
- The test decides when the file is replaced, down to between the plugin opening a file and reading it.
- A failure gives the seed and the file steps in the order they ran, so the same race can be replayed.

| Situation | What you'll see |
|---|---|
| The new test fails on some seed | `reader race: failed on seed <n> (QFR_SEED=<n> replays it)`, then the file steps that ran, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** two Neovims saving comments at the same time (quickfix-review-nvim-y4uh).

**My choices, unconfirmed:** the property is named `reader race`, in `test/test_sim_reader.lua`. Each file step in a failure shows who took it (the plugin or the simulated editor), what it did (stat, open, fstat, read, close, replace) and which file.

**Background.** `test/test_reader.lua`'s races property runs some of git's edits before a chosen `file.read` call or after a sync [E1]; one `file.read` opens, stats and reads [E3], so nothing today can act between them. `test/gen_journal.lua` `check` reports the failing seed with the steps regenerated from the seed, not the steps that ran [E2].

## The edit

### Commit 1: Add a seeded simulated filesystem and a reader race property

An in-memory fs (xqhy's sense) under a seeded scheduler of coroutines yielding at each fs call.

- **The fs**: all five calls answer from simulated files, whose stats carry every field `file.id` formats [E3], from counters. Replaced files are kept.
- **The scheduler**: the seed picks the next runnable actor; executed calls form the trace. State is fresh per seed.
- **`gen.check`** takes an optional `opts.listing(seed)` replacing the history in its failure message, here the failed run's trace.
- **The property**: the plugin actor runs `reader.new` (`at` nil) then `reader.read`; an editor replaces segments by rename. Checked: each `file.read` snapshot's bytes are the simulated file's its stat names; after a non-stale call the sink's events fold to `replay_of_read`'s comments; a fresh reader on the final files gives `gen.oracle`'s.
- Actor errors carry the seed and trace.

## Why it holds

**Property.** Every snapshot one `file.read` returns, stat and bytes, is of one file; after a replacement the next open of the path gets the new file.

```text
reader   open(seg2) -> h (file F, ino 5)    fstat(h) -> F    read(h) -> F's bytes
editor                       replace(seg2) -> new file G, ino 9
reader   open(seg2) -> h' (file G)
```

- **Open handles.** A replacement is one step that binds the path to a new, complete file with an inode never used before; a handle keeps reporting the bytes and stat of the file it opened.

**Not covered:** a replacement seen in progress (unlink, create, write). gen_journal's replacements are renames [E2], so the property needs none.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_reader.lua test/test_reader.lua test/test_gen_journal.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) `reader race` over the default seeds → passes, with at least one replacement between an open and its read, one reader that saw the new file after it, and one non-stale call compared.
- [ ] (commit 1) The same seed run twice → the same trace and result.
- [ ] (commit 1) A property forced to fail on one seed → the message gives that seed, the trace that ran and the assertion; without `opts.listing`, `gen.check`'s message is unchanged.

### Manual

- [ ] Temporarily make `fstat` answer from the path's current file instead of the handle's. `reader race` fails the snapshot check on a seed that replaces between open and fstat. Restore it.

### Code review

- Open handles holds where the simulator dispatches fs calls.

## Other steps

- [ ] (commit 1) Put the property and the Open handles rule in a comment where the simulator dispatches fs calls.

## Do not

- Do not write a replacement into the file an open handle holds, or reuse its inode: one `file.read` would pair one file's stat with another's bytes, and the reader would accept it (Open handles).
- Do not key the bytes read by path alone: a read of the replaced file overlays the old one's and fails a correct reader. Key by path and inode, as `replay_of_read` does [E1].
- Do not keep simulator state across seeds: a `QFR_SEED` replay would show a different trace.

---

## Evidence

### Code

**E1.** `test/test_reader.lua` `recorder` wraps `file.read`, keeps the bytes read by path and inode, and runs an armed hook before call number `at`, or at `fire` if no such call came; the races property arms it only for git's steps and fires it after each sync it compares.

**E2.** `test/gen_journal.lua`: steps replace a segment by writing a temporary file and renaming it over the path; `check` runs the seed in `QFR_SEED`, or seeds 1 through `SEEDS`, and raises the first failure with `listing(seed, opts)`, which regenerates `history(seed, opts)`.

**E3.** `lua/quickfix-review/file.lua`: `read` opens the path once, fstats that fd, then reads its bytes and closes it; `id` formats a stat's `dev`, `ino`, `size`, `mtime` and `ctime`.
