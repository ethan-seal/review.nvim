---
# quickfix-review-nvim-gbg3
title: A killed adopt can leave a partial snapshot under its sha
status: todo
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-20T18:32:02Z
updated_at: 2026-11-28T03:51:48Z
---

**Claim: a `qfr.lua adopt` into a project outside Git that is killed mid-copy leaves a short snapshot under its sha name [E1][E2][E3], and no later adopt replaces it, since the project then holds a review and adopt refuses [E4][E5].**

**Found by:** planning quickfix-review-nvim-jd7b's fault model (any write may land torn), 2026-11-20. **If true:** a comment's snapshot is refused, with a warning, until the same file content is saved again [E6].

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

## Then
- If the comment loses its anchor or the file is kept for good: a task "Copy every adopted snapshot through a temp", which uses the temp-then-link path outside Git too.
- If only the warning is lost and the GC drops the file: scrap this bean, with the answer as the reason.
