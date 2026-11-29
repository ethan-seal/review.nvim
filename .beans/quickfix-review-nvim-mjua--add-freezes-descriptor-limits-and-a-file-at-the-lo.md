---
# quickfix-review-nvim-mjua
title: Add freezes, descriptor limits and a file at the lock path to the fault table
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:45:29Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-5imt
    - quickfix-review-nvim-b9m6
---

## Review

**Decision: Add freezes with suspends, file-descriptor limits (`fds`) and a file at the lock path to the faults `QFR_FAULTS` can mix, and remove their separate randomized tests.**
- These three now combine with crashes, clock steps, power cuts and each other.
- Each kind keeps every check its old test made. A check that another fault can legitimately break states the condition it relies on.
- Tests only: the plugin does not change.

| Situation | What you'll see |
|---|---|
| A combination holding one of these kinds fails | `faults freeze,fds: failed on seed <n> (QFR_FAULTS=freeze,fds QFR_SEED=<n> replays it)`, the steps, then the check that failed |
| Another fault broke a condition a check relies on (for example, froze the Neovim holding the lock while another was being timed) | the trace line `skip <check>: <reason>`, and the other checks still run |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the table and the first three kinds, quickfix-review-nvim-5imt.

**My choices, unconfirmed:**
- The kinds are named `freeze`, `fds` and `lockfile`.
- `freeze` freezes one slot per run (`low`), three (`mid`) or eight (`high`), each for up to 3 s. In `mid` and `high` the machine also suspends for up to 60 s.
- `fds` sets one, three or six limits per run, each of 0 to 2 descriptors for up to 3 s, one in five machine-wide. Five runs in seven start beside a leftover lock (dead, live or empty), as today [E1].
- `lockfile` plants and removes the file once, twice or four times.

**Background.** The freeze property runs two stores with one freeze and, in three runs of four, a suspend. The descriptor-limit property adds a leftover lock whose live pid exits at a seeded step. The lock-file property plants one file [E1]. Only the lock-file property bounds a time: a refusal must come within a tenth of the lock's wait [E2]. The lock takes its flock before it looks at the lock path [E3].

## The edit

### Commit 1: Shape the three faults and their checks as table entries

Behaviour-preserving. In each of the three files, the `S.on_step` body becomes `arm` and `step` functions and the checks a `check` function, shaped as a table entry. Lock-attempt checks register with quickfix-review-nvim-b9m6's observer. Each property calls them, with its seeds and traces unchanged.

### Commit 2: Freezes and suspends as a fault kind

From `test/test_sim_freeze.lua`. Its checks are all shared ones already: no two Neovims in the locked function, the oracle after a sync, the lock and flock free at the end. `peer_timed_out` stays on its required list.

### Commit 3: Descriptor limits as a fault kind

From `test/test_sim_fds.lua`, the leftover lock included. Its checks:
- the files hold exactly the acknowledged adds;
- every sha `snapshots.put` returned has its file, and no snapshot read returns wrong lines or warns of corruption;
- a Neovim in the locked function has the lock naming it;
- no lock of a running Neovim is broken, and an unreadable lock's holder is never taken over;
- a lock left naming a store comes with its error;
- no private lock folder of a live pid is left, and the flock is free.

### Commit 4: A file at the lock path as a fault kind

From `test/test_sim_lock_file.lua`. Its checks: an attempt overlapping the file ends ok or refused, and a refusal comes within a tenth of the wait; no refusal before the file is there; no locked function runs while it is; it is never renamed or changed, and it can be removed; afterwards the lock is taken again; nothing of a live pid is left at or beside the lock path; the files hold exactly the acknowledged adds. A lock attempt checked after a crash or reboot expects the refusal while the file is there.

Each commit deletes its property, run, coverage list and same-seed test; `faults`'s same-seed test covers the kind.

## Why it holds

**Property.** As in quickfix-review-nvim-5imt's property, plus each kind's checks wherever their conditions hold.

- **Rule K1, skip by condition, never by combination.** A check names the condition it relies on and is skipped, with a traced line, only in a run where that condition failed. The refusal's time bound and its "ok or refused" outcome rely on this: during the attempt, no slot was frozen and no descriptor limit was active. A suspend moves only the wall clock, so it is not part of that condition.
- **Rule K2, baselines restart at a reboot.** A cut resets the monotonic clock, so the lock file's plant time and its state are read again from the disk the cut left.

**Not covered:** a time bound that holds under a freeze, measured as time minus frozen time; not planned.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_faults.lua test/test_sim_freeze.lua test/test_sim_fds.lua test/test_sim_lock_file.lua
```
→ exit 0

- [ ] (commit 1) For seeds 1 to 50, the three properties' traces are byte for byte those before.
- [ ] (commits 2, 3) Over the default seeds, `freeze` alone and `fds` alone reach their old coverage lists. A pair with `crash` freezes, or limits, a slot that later crashes.
- [ ] (commit 4) Over the default seeds, `lockfile` alone covers refused, refused in flight and retaken. With `freeze`, at least one skip is traced and the other checks run. With `power`, a cut with the file planted leaves the attempt after the reboot refused.

### Manual

- [ ] (commit 4) Make the lock wait instead of refusing a file at its path. `faults` fails in `lockfile` alone and in its pairs.

## Do not

- Do not skip a check for a whole combination because one of its kinds can break the condition. That hides every run where it held (rule K1).
- Do not wrap `lock.with_lock` in a kind; register with the observer. Stacked wrappers silently pass each other's calls through.

---

## Evidence

### Code

**E1.** `test/test_sim_freeze.lua` `run` suspends unless its mode is `none` (one of four). `test/test_sim_fds.lua` `run` plants a dead, live or empty leftover lock in five runs of seven, and the live pid exits at a seeded pick. `test/test_sim_lock_file.lua` `run` plants the file once.

**E2.** `test/test_sim_lock_file.lua` fails a refusal that comes later than `AT_ONCE_NS`, a tenth of the lock's 1 s wait, after the file was planted or the attempt began.

**E3.** `lua/review/store/lock.lua` `with_lock` takes the flock, waiting up to `WAIT_MS`, before it takes or refuses the lock directory.
