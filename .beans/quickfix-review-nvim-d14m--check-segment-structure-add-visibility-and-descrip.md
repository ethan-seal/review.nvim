---
# quickfix-review-nvim-d14m
title: Check segment structure, add visibility and descriptor cleanup in simulations
status: draft
type: feature
priority: normal
created_at: 2026-11-29T22:01:25Z
updated_at: 2026-11-29T22:04:07Z
parent: quickfix-review-nvim-7rxr
blocked_by:
    - quickfix-review-nvim-6thq
    - quickfix-review-nvim-b9m6
    - quickfix-review-nvim-sssq
    - quickfix-review-nvim-5imt
    - quickfix-review-nvim-mjua
---

## Review

**Decision: Check segment files, immediate add visibility and descriptor cleanup in every compatible seeded run.**
- Each check is test-only and leaves the schedule unchanged.
- Production writers only append to journal segments; acknowledged adds appear in memory immediately; finished processes leave no open file descriptions.
- Editor-driven journal races are excluded from structural checks while the editor is changing files.

| Situation | What you'll see |
|---|---|
| A plugin write changes existing segment bytes, breaks segment structure, or exceeds the configured size bound | The run fails at the next observer pass with the segment path and violated rule |
| An add returns success but is absent from the store's comments | The add fails with its body and actor |
| A finished actor still owns a descriptor or flock | The run fails with the actor and descriptor |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the observer seam and snapshot checks (quickfix-review-nvim-6thq); lock invariants (quickfix-review-nvim-izpl); sync-after-ack (quickfix-review-nvim-s5r8); crash exactness (quickfix-review-nvim-8bej); edits surviving crashes (quickfix-review-nvim-qfe3).

**My choices, unconfirmed:** segment size may exceed the configured limit by at most one encoded event; structural checks exclude the editor-race run.

**Background.** The journal property has an editor actor that intentionally replaces, removes and rewrites segments, including torn and headerless states; production store writes are separately tracked in the simulation [E1]. The writer property checks final lists and unique event IDs, but not visibility immediately after an add or descriptors at actor completion [E2].

## The edit

### Commit 1: Check production segment mutations and shape

Register a between-pick observer for seeded runs without editor actors [E3]. Remember bytes by inode and segment number. A production store may extend a segment's bytes but may not change prior bytes; once a successor exists, a sealed predecessor remains unchanged. Check numbering, matching journal IDs and segment numbers in headers, newline termination for sealed segments, and the configured size bound plus one event. Rebaseline after a simulated power cut; do not compare editor changes.

### Commit 2: Check successful adds are immediately visible

In the shared add helper, after `store.add` returns success, require `journal.comments()` to include that body's new comment before the actor's next action [E3]. Apply to every seeded add workload.

### Commit 3: Check descriptors are closed at process completion

At each actor's completion, require no entry in `S.handles` owned by its process. When an outermost lock call returns, require that process holds no flock. Exclude a killed process's intentional kernel-close path only until `S.kill` has completed.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_writer.lua test/test_sim_crash.lua test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) A production write that rewrites an existing byte, a mismatched header, a segment gap, an unterminated sealed segment, or a segment above the bound fails; a normal append, editor rewrite and post-cut rebaseline pass.
- [ ] (commit 2) A successful add is visible immediately; removing it from the reducer before the check fails.
- [ ] (commit 3) A finished actor's open descriptor and a returned lock call's held flock each fail; normal close and killed-process cleanup pass.

### Manual

- [ ] Break each assertion once in a throwaway run and confirm the matching failure names the seed and trace.

---

## Evidence

### Code

**E1.** `test/test_sim_journal.lua` has an editor actor that changes segment files, and the store actor's writes pass through `S.fs.write`; the test deliberately creates torn lines and headerless segments.

**E2.** `test/test_sim_writer.lua` compares stores' comment lists after the run and checks event-ID uniqueness; `test/sim_fs.lua` records open handles with their owning actor.

**E3.** `test/sim_fs.lua` exposes `S.observe` between scheduler picks, and `test/sim_check.lua` records acknowledged adds after `store.add` returns true.
