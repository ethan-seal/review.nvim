---
# quickfix-review-nvim-o6wk
title: Check with a property test that comments follow their lines through git checkouts
status: draft
type: task
created_at: 2026-11-18T05:08:23Z
updated_at: 2026-11-18T05:08:23Z
---

## Review

**Decision: a property test that every comment follows its lines as git moves the file between versions.**
- A property test over generated file histories, with each generated line tagged, so the test knows where every line truly went without asking the plugin.
- Tests only: nothing a user sees changes.
- It checks where the plugin puts comments today; any failure it finds is filed as its own bug.

| Situation | What you'll see |
|---|---|
| a change makes a comment land on the wrong lines, or miss an edit to them | `scripts/test.sh` fails with `follow their lines: failed on seed <n> (QFR_SEED=<n> replays it)`, the file's versions, and the comment's expected and actual place |
| `QFR_SEED=<n> scripts/test.sh test/test_follow.lua` | runs that one history |

**Breaks or can't be undone:** nothing.

**Not in this bean:** a comment whose snapshot is missing (the fallback search) or was never saved (not planned); the snapshot GC race (not filed); following edits typed into a loaded buffer through its tracking extmarks (not planned).

**My choices, unconfirmed:** the file name `test/test_follow.lua`; 200 seeds for the pure property and 20 for the one that runs git.

**Background**: a comment's anchor names a snapshot of the file it was written on. For a file not loaded in a buffer, `track.relocate` diffs that snapshot against the file as it is now and maps the commented range through the diff [E1, E2, E5]. No relocation test generates histories [E7].

## The edit

### Commit 1: Check that comments follow their lines through generated file histories

`test/gen_lines.lua`, a seeded generator of a file's versions whose lines carry identities.

- **`gen_lines.history(seed, opts)`**: versions 1..N, each a list of `{ id, text }`. Each step is an insert, delete, edit (new id and text), block move, or copy of a line's text elsewhere; `opts.kinds` limits them.
- **Text**: ASCII words, never reused in a history unless a step copies text or adds a trivial line (`end`, `}`, blank); some seeds draw neither.
- **Size**: 1 to 40 lines. Never empty, as no lines and one blank line are one snapshot [E6]; at most 40, so no anchor is cut short [E3] and E8 applies.
- Uses `gen.rng` and `gen.check` from `test/gen_journal.lua` [E4]. `gen.check` takes `opts.listing(seed)`, used here to print the file's versions in place of the default journal listing.

`test/test_follow.lua` (in `test/run.lua`): for each pair of versions (a, b), either order, and ranges drawn in a, it builds the anchor with `context.anchor` given the version's lines and the sha `snapshots.put` returned for them [E3], calls `track.relocate` with b's lines and checks Rules A and B. A sha with no stored snapshot would take the search path [E1].

### Commit 2: Follow comments through real git checkouts

`gen.check` takes `opts.seeds`, a seed count in place of `gen.SEEDS`. A second property, on 20 seeds, commits each version to a scratch git repo, adds comments through the plugin at a checkout of a with the file loaded, then wipes the buffer (`:bwipeout`), so `store.pos` reads from disk [E5]. It then runs `git checkout` of each other version, sets the file's mtime to a value no earlier checkout had, and asks `store.pos`. The answer must equal `track.relocate` on b's lines.

## Why it holds

**Property:** a relocated comment is outdated or on lines with its text; when text is never repeated and the lines a and b share are in the same order, it is outdated only when its lines changed.

- **Rule A, never other text.** When the state is current or shifted, b's lines in the range have the anchored text, in the snapshots' canonical form [E1, E2, E6]. Holds in every history; with text never repeated, the same text is the same line, so an edited, deleted, reordered or split comment is outdated.
- **Rule B, untouched lines are followed.** When text is never repeated and the lines a and b share are in the same order, a comment whose lines are all present, in order and adjacent, is at their exact place: current when the line numbers are unchanged, else shifted [E8].

**Not covered:** where an outdated comment is placed; with repeated text, a comment may follow another line with the same text; with a move, a comment on lines that did not move may be outdated; a file emptied after a comment on a blank line; a checkout that leaves the file's size, mtime and inode all unchanged, which serves a stale cached position [E5].

## Verify

### Tests

The new properties.

  scripts/test.sh test/test_follow.lua

→ exit 0

The whole suite.

  scripts/test.sh

→ exit 0

- [ ] (commit 1) generator: the same seed gives the same versions; over 200 seeds each kind is drawn at least once, and Rule B's case (no repeated text, the lines a and b share in the same order) is reached in at least a quarter of the pairs
- [ ] (commit 1) follow their lines: Rules A and B after every pair of versions, on 200 seeds; a failure lists the file's versions
- [ ] (commit 2) follow their lines through git: `store.pos` after each checkout equals `track.relocate` on that version's lines, on 20 seeds

### Manual

- [ ] Change `track.map_range` to return 'current' for a range a hunk overlaps, run `scripts/test.sh test/test_follow.lua` → it fails naming a seed; restore it. Not a test: it edits the code under test.
- [ ] Change `from_disk` and the position cache to reuse their entries by inode alone, run the git property → it fails, on a filesystem that gives the new file the same inode number (ext4 here); restore it.

### Code review

- Each rule's condition in the oracle is computed from identities, never from diffing a and b.

## Other steps

- [ ] (commit 1) A comment above the property in `test/test_follow.lua` states the property and Rules A and B.

## Do not

- Do not compute the oracle with `vim.diff` or `track.diff`: the test would then agree with the code it checks.
- Do not check Rule B, or Rule A by identity, on histories with repeated text: the diff may legitimately align a copy, and the test would fail on correct code.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/track.lua` relocate: a comment with no snapshot sha, or whose sha is the content's, is current at its anchor lines; otherwise the snapshot is read and diffed against the content (histogram, canonical form) and the range mapped through `map_range`; a missing snapshot falls back to `search`.

**E2.** `lua/quickfix-review/track.lua` map_range: the range is outdated when a hunk that changes or deletes old lines overlaps it, or a pure insertion lies strictly inside it; else shifted if either end moved, else current.

**E3.** `lua/quickfix-review/context.lua` anchor: given `pre = { lines, sha }` it builds the anchor (sha, lnum, end_lnum, lines, before, after) from those lines without reading a buffer or storing a snapshot; it keeps at most `ANCHOR_MAX_LINES` (50) commented lines.

**E4.** `test/gen_journal.lua` exports `rng(seed)` and `check(name, fn, opts)`, which runs `fn` on seeds 1..`SEEDS`, or once on `QFR_SEED`, and on a failure names the seed and prints its own journal history's listing; it takes no seed count.

**E5.** `lua/quickfix-review/track.lua` pos: a position comes from the comment's tracking extmark in a loaded buffer, else from_disk, which relocates against the file on disk; both from_disk's read and the position cache above it are reused while the file's size, mtime (seconds and nanoseconds) and inode are unchanged.

**E6.** `lua/quickfix-review/snapshots.lua` canonical: the lines joined with "\n", plus a final "\n", so no lines and one blank line give the same snapshot.

### Lists

**E7.** No relocation test file runs a generated property.

  grep -l "gen.check" test/test_relocate.lua test/test_track.lua

→ exit 1

### Outside

**E8.** Neovim 0.12.6's histogram diff (`vim.text.diff`), on files whose lines are all unique, changed by inserts, deletes and edits only, puts no line that both files share in a hunk. Checked 2026-11-17 here: 3000 random pairs of up to 40 lines, 0 diffs that changed a shared line.
