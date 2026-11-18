---
# quickfix-review-nvim-giyp
title: Move the journal's read position into a reader whose sync step changes nothing unless it completes
status: completed
type: task
priority: normal
created_at: 2026-11-15T03:59:00Z
updated_at: 2026-11-18T02:38:39Z
parent: quickfix-review-nvim-xeal
blocked_by:
    - quickfix-review-nvim-ghjn
    - quickfix-review-nvim-ku5u
---

## Review

**Symptom**: when git removes or replaces a review file while Neovim reads it, the read can crash with `attempt to index local 'nst' (a nil value)`, or add the new file's lines as if appended.

**Decision: read each review file once per check, and take everything from that one read.**
- A TOCTOU (time-of-check to time-of-use) race between Neovim's separate opens of a file and git.
- A file replaced partway through is read whole or the review reloads, never half of each.
- Third of five refactors of the journal's reading; nothing else changes.

| Situation | What you'll see |
|---|---|
| git removes or replaces a review file mid-read | the review reloads and shows the files as git left them |
| a review file changes just as a load finishes reading it | `<events dir> changed while it was read; the review will not be modified until the file is fixed`; the next sync reloads |

**Breaks or can't be undone:** nothing

**Not in this bean:** start-up reading through the reader (quickfix-review-nvim-1cz5); a sealed segment changed later (quickfix-review-nvim-wuij); checking more than the last 256 bytes (quickfix-review-nvim-et1c).

**My choices, unconfirmed:** the message `<events dir> changed while it was read`.

**Terms:** **step**: one pass of a sync's reading: the rest of the current segment, or (a move-on) all of it and all of the next. Code: the loop in `reader.read`.

**Root cause**: `journal.read_tail` (`lua/quickfix-review/store/journal.lua`) looks at each path several times; git can act between any two [E1]:

```
read_tail, moving on to segment n+1          git checkout
  1  fs_stat(n+1)            exists
  2  read_header(n+1)        header ok
                                              removes n+1
  3  fs_stat(n+1) -> nst     nil
                                              writes the new n+1
  4  log.read(n+1)           parses the new file
     nst.ino                 attempt to index local 'nst' (a nil value)
```

The segment being read races the same way, and the tail kept and a sealed segment's hash come from further opens [E1].

**Reproduction**: write `000002.jsonl` with its header and one add line; wrap `log.read_header` to rename it aside after it returns, and `log.read` to rename it back first; sync → the Symptom's error.

**Expected**: no error; the new comment is listed and `journal.position()` names segment 2.

## The edit

### Commit 1: Pin the sync's behaviour before moving it

Tests only, in `test/test_sealing.lua`: properties of a sync over generated histories, which hold today and after every later commit (see Verify).

### Commit 2: Keep the journal's position in a reader

A reader is a cursor over the journal's segments that owns checking a file against what it read. No behaviour change, but for the refusal in the table.

- **`lua/quickfix-review/store/reader.lua`** (new). The cursor is the segment it is in, how far it has read, and what it saw there (the inode, the last 256 bytes, and each sealed segment's size and hash). Today's `current_prefix` moves in as `reader.prefix`.
- **`reader.new`** builds one from the fields `journal.load` has today, until quickfix-review-nvim-1cz5 replaces it. If the tail could not be read, it refuses, and `load` fails with `<events dir> changed while it was read`, keeping the reader it had.
- **`journal.lua`.** `synced` holds one reader in place of those fields (non-nil exactly when the review is v3), and every function that used them goes through it; they are used nowhere else [E3]. `replay` and `read_tail` share one `sink` that applies events and counts them.
- `test/test_reader.lua` (new) is added to the list in `test/run.lua`.

### Commit 3: Add reader.read

One call that brings a reader up to date, or says it cannot. `reader.read(R, sink)` moves the cursor to the end of the journal and hands each new event to `sink`. It returns `true`, `'stale'` (the cursor no longer matches the files: load the review again) or `nil, err`. Whether anything was read, the caller learns from `sink`. Nothing calls it yet.

It works in steps. A step either reads the rest of the current segment, or, when a next segment exists, reads the current one whole and moves on to the next. Each step:

- reads each file once, through `file.read` (quickfix-review-nvim-f4bv), and takes the inode, the tail, the events and a sealed segment's size, hash and stat identity (`id`, for quickfix-review-nvim-wuij) all from that read (Rule A);
- reads the next segment before the whole of the current one (Rule C);
- checks the read against the cursor (same inode, not shorter, same last 256 bytes) and parses it before changing anything; a failed check is `'stale'` (Rule B);
- then moves the cursor and calls `sink`.

The loop stops at a step with no complete new line, so a torn last line cannot loop. After a step has moved the cursor, a later `'stale'`, or an error from a step that found a next segment, ends the call `'stale'` (Rule C). Any other error ends it `true`, so what was applied is shown; the next sync meets the error again.

### Commit 4: Read the journal through reader.read

A sync and a seal read the journal only through the reader.

- `read_tail` becomes its guard plus `reader.read`, keeping its four return values: `'stale'` is its fourth, on which the sync reloads; `nil, err` its error, on which the sync refuses the review; whether anything changed comes from the sink's count. `nst` goes.
- `seal_if_due` no longer records the sealed hash itself; the step that moves on does.

## Why it holds

**Property:** after a sync that does not reload, the comments in memory are exactly those in the bytes the cursor says it has read.

```
sync 1     file.read(n+1)   the old n+1, on one fd: its header, events and inode
                                                     git removes n+1 and writes a new one
           file.read(n)     whole; matches the cursor
           cursor → n+1 with read 1's inode; its events go to sink
next sync  file.read(n+1)   a new inode, not the cursor's → 'stale', nothing changed → reload
```

- **Rule A, a step looks once.** All a step keeps (inode, tail, events, hash) comes from its own reads, one fd per file (quickfix-review-nvim-f4bv). Covers sync 1: whatever git does, the cursor and the comments describe the same file.
- **Rule B, check, then change.** A step checks and parses before it moves the cursor, and calls `sink` last, so a failed step changes nothing. Nothing outside `reader.lua` moves the cursor (Code review). Covers the next sync.
- **Rule C, next segment first.** A step reads n+1 before reading n whole. The plugin appends to n only while n+1 doesn't exist [E2], so that read holds every line of n. A step that finds n+1 and then fails ends the call `'stale'`, so a comment command reloads rather than appends to n.

**Not covered:** the quickfix view, which can miss what is in memory after a failed reload, as today; git creating n+1 between a sync and the comment written after it (git takes no lock).

## Verify

### Tests

The reader's properties, and the sealing tests.
```sh
scripts/test.sh test/test_reader.lua test/test_sealing.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

Properties run over histories from `test/gen_journal.lua`, through `gen.check` against `gen.oracle` (quickfix-review-nvim-ku5u).

- [ ] (commit 1) it settles: after any history without git steps, at most two syncs bring the comments in memory to the oracle's, and no sync raises a Lua error.
- [ ] (commit 1) no needless reload: a sync with no outside change since the last one does not reload.
- [ ] (commit 1) a checkpoint written after a move-on loads at the next start (`restart`) with the same comments.
- [ ] (commit 2) a tail that could not be read: `reader.new` with `tail = nil` and `offset > 0` → `nil, 'stale'`, and that `load` fails with `changed while it was read`, the review in memory unchanged.
- [ ] (commit 3) same as today: without git steps, `reader.read` sinks the events `read_tail` applies and ends at the same position.
- [ ] (commit 3) whole or nothing: with one `file.read` call made to fail (`ENOENT`, `EIO` or a short read; the seed picks which call), `R` and the events sunk are those of the last step that moved the cursor.
- [ ] (commit 4) races: with a history's git steps run inside a `file.read` wrapper between two of a sync's calls (the seed picks where), after each sync that did not reload the comments in memory are a replay of the bytes `file.read` returned for the cursor's segments; and it settles.
- [ ] (commit 4) no append behind a segment: with comment commands mixed in, no segment gains a line after the next one exists.
- [ ] (commit 4) the Reproduction, as a fixed case, wrapping `file.read`: the next segment is away between two of the sync's reads → Expected.

### Manual

- [ ] Remove the comparison of the last 256 bytes from a step's check and run `scripts/test.sh test/test_reader.lua` → "races" fails; restore it. Not a test: it needs a temporary edit to the code under test.

### Code review

The rows hold from commit 4.

`lua/quickfix-review/store/journal.lua` assigns no position field of `synced`.
```sh
grep -nE "synced\.(seg|path|ino|offset|lines|tail|sealed)\b" lua/quickfix-review/store/journal.lua
```
→ 0 lines

`lua/quickfix-review/store/journal.lua` no longer stats the next segment before reading it.
```sh
grep -cw "nst" lua/quickfix-review/store/journal.lua
```
→ prints `0`

- Rules A, B and C each hold in the finished code.
- Every assignment to a reader field, including through an alias, a nested field (`sealed[n].sha`) or `table.insert`, is in `reader.new` or a step's commit; `prefix` and the checks assign none.
- In `reader.read`, no `R.` field is assigned and `sink` is not called above the last `return 'stale'` or `return nil, err` of either kind of step.

## Other steps

- [ ] (commit 3) The property and Rules A, B and C are in a comment above `reader.read`.

## Do not

- Do not read the current segment before checking for the next one in a step: Rule C rests on that order.
- Do not take `ino` or `tail` from a stat or open other than the snapshot parsed (Rule A): if a rename lands between the two opens, the position names a file whose bytes were never applied, and the next sync adds the new file's lines as if they had been appended, with no reload.
- Do not call `sink` before the step's assignments: a sink that errors would leave events applied with the position before them, and the next step would apply them again.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/journal.lua` `read_tail` takes each thing it keeps from its own look at the path, in this order:
1. `uv.fs_stat` of the current segment: its inode and size.
2. `tail_at`, an open: the 256 bytes before the position, compared with the tail kept.
3. `uv.fs_stat` of the next segment: whether it exists.
4. `log.read`, an open: the new lines. It returns the file's `ino`, which `read_tail` ignores.
5. `tail_at` again, an open: the tail it keeps.

Moving on to the next segment:

6. `hash_read`, an open: the current segment's sealed hash, assigned before step 7 can return stale.
7. `log.read_header`, an open: the next segment's header.
8. `uv.fs_stat` of the next segment, into `nst`.
9. `log.read`, an open: the next segment's lines.
10. `nst.ino` becomes the position's inode, with no nil check, and `tail_at` takes its tail through one more open.

`load` also takes its tail through `tail_at`, after its read.

**E2.** `lua/quickfix-review/store/sync.lua` `mutate_at` does, under the lock:
1. a sync, which moves on whenever segment n+1 can be read. A stale sync reloads, and a failed one returns before step 2.
2. `journal.append`, to the segment the sync ended on.
3. a second sync, which reads back what was appended.
4. `journal.seal_if_due`, the only place the plugin creates segment n+1.

So the plugin appends nothing to segment n once its sync has found n+1. Git takes no lock, so it can create n+1 after step 1.

### Lists

**E3.** The position fields of `synced` are used only in `lua/quickfix-review/store/journal.lua`.
```sh
grep -rlE "synced\.(seg|path|ino|offset|lines|tail|sealed)\b" lua | sort
```
```expect
lua/quickfix-review/store/journal.lua
```
