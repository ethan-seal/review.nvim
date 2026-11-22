---
# quickfix-review-nvim-fy4w
title: Run the simulated tests on the in-repo layout
status: todo
type: task
priority: normal
created_at: 2026-11-22T20:51:54Z
updated_at: 2026-11-22T22:14:34Z
parent: quickfix-review-nvim-dl1m
---

## Review

**Decision: Run every simulated test on a review kept inside the Git repo, where reviews live by default.**

- Tests only: you see no change in use.
- The simulated runs then cover what a review kept in the repo adds: lock files and temporary files under `.quickfix-review/local/`, and the `local/.gitignore` and `events/.gitattributes` the plugin creates on first use [E2][E3].
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| A simulated test fails on a review kept in the repo | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)`, then the steps that ran, then the assertion. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** reviews kept at `storage_file` or in stdpath('data') in the simulator, not planned (the tests on disk still cover them); snapshots, which the simulated tests don't write, not planned.

**My choices, unconfirmed:** the simulated repo is `/sim/repo`, its review `/sim/repo/.quickfix-review`, and a run starts with only `/sim/repo` made.

**Background.** `test/sim_fs.lua` `M.LOC` is laid out as a `storage_file`'s [E1]; with the default options a Git toplevel's review is in the repo [E2]. Every change goes through `journal.locked` [E5], which seeds the marker files before taking the lock [E3], and new segments' temps go to `local/tmp` [E4]. The simulated stores never call `location.resolve`: their review service returns `M.LOC`.

## The edit

### Commit 1: Simulate the in-repo layout

`M.LOC` becomes the table `location.repo_location('/sim/repo/.quickfix-review')` returns (so `in_repo` is set), and each simulation starts with only `/sim/repo` made, so the plugin creates the review's directories and markers itself. Every test site that builds a path from the layout or makes `/sim` (the segment temp `EVENTS .. '.tmp.' .. pid` in `test_sim_kill.lua`, the `S.mkdirs('/sim')` calls) follows `M.LOC`; the segment temp becomes `local/tmp/events.tmp.<pid>` [E4]. The comment by `S.kill` listing the byte writes a store makes gains the marker temps. Every property keeps its checks; `test_sim_kill.lua`'s coverage gains kills mid-write of a marker's temp, and if the default seeds stop reaching a coverage kind, the kill targeting is retuned, not the list.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_writer.lua test/test_sim_journal.lua test/test_sim_kill.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) The store properties (`test_sim_writer.lua`, `test_sim_journal.lua`, `test_sim_kill.lua`) pass on the in-repo layout; after a run with a change, `local/.gitignore` holds `*\n`, `events/.gitattributes` holds `*.jsonl merge=union\n` [E3], and every segment temp was written under `local/tmp` [E4].
- [ ] (commit 1) A kill mid-write of a marker's temp → the marker there only if an earlier change made it; the next change makes it whole; the dead pid's temp stays in `local/tmp` unless a store given that pid writes its own [E3].

### Manual

- [ ] (commit 1) Point `M.LOC` back at the `storage_file` layout. The marker and `local/tmp` checks fail.

## Do not

- Do not create `.quickfix-review/events` or the markers in the test setup: the plugin's own creation is what the in-repo runs exist to cover. `test_sim_kill.lua`'s planted lock from an earlier Neovim may still make `local/`, as such a lock predates the run.

---

## Evidence

### Code

**E1.** `test/sim_fs.lua` `M.LOC` lays the simulated review out as a `storage_file`'s, with no `tmp`.

**E2.** `lua/quickfix-review/store/location.lua` `resolve`, with no `storage_file` or `storage_dir` set and git answering, gives a Git toplevel's review `repo_location(<root>/.quickfix-review)`: locks under `local/`, temps in `local/tmp`.

**E3.** `lua/quickfix-review/store/journal.lua` `locked` calls `location.seed_markers` before taking the lock. It makes `local/tmp`, then on every call writes a temp in `local/tmp` for `local/.gitignore` (`*\n`) and for `events/.gitattributes` (`*.jsonl merge=union\n`), linking each only where the marker is missing and unlinking the temp.

**E4.** `lua/quickfix-review/store/journal.lua` `create` and `seal_if_due` pass `location.ensure_tmp`'s directory to `segment.create`, which then names its temp `<tmp_dir>/events.tmp.<pid>`; `create_file` first unlinks a temp of that name.

**E5.** `lua/quickfix-review/store/sync.lua` `mutate_at` runs every change through `journal.locked` on the store's review.
