---
# quickfix-review-nvim-gbg3
title: A killed adopt can leave a partial snapshot under its sha
status: completed
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-20T18:32:02Z
updated_at: 2026-11-28T14:59:53Z
---

**Claim: a `qfr.lua adopt` into a project outside Git that is killed mid-copy leaves a short snapshot under its sha name [E1][E2][E3], and no later adopt replaces it, since the project then holds a review and adopt refuses [E4][E5].**

**Found by:** planning quickfix-review-nvim-jd7b's fault model (any write may land torn), 2026-11-20. **If true:** a comment's snapshot is refused, with a warning, until the same file content is saved again [E6].

## Background

Each snapshot is a copy of a commented file, named by the sha256 of its content, so a comment can be followed through later edits. How a killed adopt leaves a bad one:

1. Adopt renames the copied journal into place first, then copies the snapshots [E4].
2. Outside Git there is no temp folder, so each snapshot is written straight to `<to>/<sha>` [E1].
3. `copy_file` creates that name, then fills it in one write; only a returned error removes it, and a killed process returns nothing [E2].
4. So the name exists with fewer bytes than the content its sha was taken over [E3].
5. A later adopt is refused, since step 1's journal is there; were it run, it would skip the name as already copied [E4][E5].
6. Reading the snapshot refuses it, with a warning [E6].

**How it works:** `doc/quickfix-review.txt`, `*quickfix-review-outdated*`, for what a missing or corrupt snapshot does to a comment's position.

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` `copy_snapshots` gets `tmp_dir` from `location.ensure_tmp` of the current project, which is nil outside Git; without it, it writes each snapshot straight to `<to>/<sha>` with `copy_file`; with it, it copies to a temp and links that into place.

**E2.** `lua/quickfix-review/store/adopt.lua` `copy_file` opens the target with `'wx'`, fills it in one `fs_write`, and removes it only when a call returns an error, so a kill mid-write leaves the short file.

**E3.** `lua/quickfix-review/snapshots.lua` `put` names each snapshot the sha256 of its content.

**E4.** `lua/quickfix-review/store/adopt.lua` copies the snapshots after it renames the adopted journal into place, and `refusal` refuses a project whose journal is not empty.

**E5.** `lua/quickfix-review/store/adopt.lua` `copy_snapshots` skips a name that already exists in `to`, taking it for the same content.

**E6.** `lua/quickfix-review/snapshots.lua` `get` refuses, warning once, a file that does not end in `\n` or does not hash to its name; `put` rewrites a file at that sha whose bytes differ.

## Question

Does the snapshot GC in `lua/quickfix-review/store/maintenance.lua` remove or keep a snapshot that does not hash to its name, and does a refused snapshot cost the comment more than its warning (its anchor, its outdated state)? Answer by reading `maintenance.lua` and the callers of `snapshots.get`.

## Answer

Kept for good, and the comment loses more than the warning: it can lose its outdated state, or land on the wrong lines. 2026-11-28, read at `043ec06`.

**How the kill leaves it.** Adopt makes the journal live before it copies any snapshot, and outside Git it writes each copy under its final name:

```text
M.adopt (project outside Git, so tmp_dir is nil)
  copy segments to events.adopt-<pid>, rename it to events/
      the journal is live: its comments name snapshot shas
  copy_snapshots, for each sha the target lacks:
    copy_file: fs_open(<to>/<sha>, 'wx')   the name exists, 0 bytes
               fs_write(all bytes)         part of them, until it returns
               fs_fsync, fs_close
      ◀── kill here: <to>/<sha> is empty or short, and every later sha
          is never copied (missing, so searched for without a warning)
```

`copy_file`'s cleanup (remove the target on a short write or a failed fsync) is code the killed process never runs.

**Why it doesn't heal.** Nothing that runs later deletes or replaces it:

| Later event | What it does to the short file |
|---|---|
| The startup sweep (`maintenance.lua` `sweep_tmp`) | Nothing: it removes only `<name>.tmp.<pid>` names; no snapshot GC since `833ed0e` (2026-11-22, "Remove the snapshot GC and keep orphan snapshots") |
| A second `qfr.lua adopt` | Refused: the project now holds a non-empty journal (`refusal`). Were it allowed, `copy_snapshots` skips a name that exists |
| A comment relocated (`snapshots.get`) | Warns once per Neovim session and ignores it; never deletes or repairs |
| A save (`buffer_sync`) | Puts a snapshot of the saved content, a different sha, and moves current or shifted comments to it; the short file stays, still named by every outdated comment |
| `:ReviewReanchor` on an outdated comment | Same: that comment moves to a new snapshot of the buffer; the file stays |
| A new comment added while the buffer holds exactly that old version | Heals it: `context.anchor` puts that content, and `snapshots.put` rewrites a file whose bytes differ |

Only the last row repairs the file, and only while the commented file is byte for byte (canonically) the version it was when the old review's comment was made. While that holds, no comment reads the snapshot (the shas match), so the damage is silent; once the file is edited, healing needs that version back plus a new comment on it. b14i stops new short files; it does not repair one an earlier killed adopt left.

**Relocation degrades.** `rg -l 'snapshots\.get\(' lua` → `lua/quickfix-review/track.lua` only. A comment's anchor, stored in the journal, holds its range, its first 50 lines, 2 context lines each side, and the sha of a snapshot of the whole file. With the snapshot, relocation diffs old file against new and knows every change; without it, it guesses from the stored lines. Where a comment ends up, and what a save then does with it:

```text
Finding a comment (track.relocate)

file content = the comment's snapshot?
├─ yes ─▶ current, at the anchor's lines (snapshot not read)
└─ no ──▶ read the snapshot (snapshots.get)
          ├─ reads fine ─▶ DIFF the whole file against it (map_range):
          │                exact, sees every changed line
          └─ corrupt ────▶ warn once, then SEARCH (track.search), a guess:
                           the anchor's first 50 lines, within ±200 lines,
                           ranked by 2 context lines each side
          either way: current, shifted or outdated

On the next save (buffer_sync)

comment's state?
├─ current or shifted ─▶ re-anchored where it landed, fresh snapshot:
│                        a wrong search result becomes permanent
└─ outdated ───────────▶ keeps the corrupt sha: searched again on every
                         relocation until :ReviewReanchor
```

The anchor itself (lnum, lines, before/after) lives in the journal and is kept; only the way it is followed changes. Search and diff agree on small shifts and on edits inside the commented lines (both outdated). They differ here, each row run through `track.map_range(track.diff(old, new))` and `track.search(new, anchor)` in headless Neovim:

| Edit to the file after the adopt | Diff (good snapshot) | Search (corrupt snapshot) | After the next save |
|---|---|---|---|
| 300 lines inserted above a 2-line comment at 10-11 | shifted to 310-311 | outdated, shown at 10-11 | keeps the corrupt sha, stays at the wrong lines |
| An identical block with the same 2 context lines appears nearer the old line than the moved original | shifted to the original (14) | shifted onto the copy (4) | re-anchored on the copy for good |
| A 70-line comment, its 60th line edited | outdated | current (search compares only the first 50 lines) | re-anchored over the edit: the outdated state is lost for good |

A block of only trivial lines (`end`, `}`, blank) found in several places with equal context is outdated by search (`track.search`'s tie rule), where the diff can still follow it.

So relocation costs more than the warning: a re-anchor on save makes a wrong search result permanent, and a missed one leaves the comment outdated at its old lines.

**Docs.** `doc/quickfix-review.txt` said a missing snapshot makes a comment outdated, did not describe the search, and still described the removed snapshot GC. Fixed in the same pass (2026-11-28).

Then: the first branch. Filed quickfix-review-nvim-b14i "Copy every adopted snapshot through a temp", blocked by this bean and blocking quickfix-review-nvim-deq9 (whose snapshot-hash check would otherwise fail on a killed adopt outside Git).

## Then
- If the comment loses its anchor or the file is kept for good: a task "Copy every adopted snapshot through a temp", which uses the temp-then-link path outside Git too.
- If only the warning is lost and the GC drops the file: scrap this bean, with the answer as the reason.
