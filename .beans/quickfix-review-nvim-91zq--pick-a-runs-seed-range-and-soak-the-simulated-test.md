---
# quickfix-review-nvim-91zq
title: Pick a run's seed range and soak the simulated tests for a set time
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:51:03Z
parent: quickfix-review-nvim-ywcj
---

## Review

**Decision: Raise the default seeds to 500, let a run pick its seed range, and add a script that soaks the simulated tests for a set time.**
- Many more seeds per run; each seed still replays alone with `QFR_SEED=<n>`.
- `scripts/soak.sh` runs the seeded test files in parallel over fresh seed ranges until its time is up, then reports.
- Tests only. The plugin does not change.

| Situation | What you'll see |
|---|---|
| `QFR_SEED_START=<s> QFR_SEEDS=<n> scripts/test.sh <file>` | each simulated test runs on seeds s to s + n − 1 |
| `scripts/soak.sh --minutes 30` and no failure | `soak: <n> seeds over <files> files in <m> min, no failure`, exit 0 |
| `scripts/soak.sh` meets a failure | `soak: FAILED <file> seed <n>; see <out>/failures/`, exit 1 once every parallel run has finished |

**Breaks or can't be undone:** nothing.

**Not in this bean:** running it nightly, quickfix-review-nvim-1iip; on the server, quickfix-review-nvim-8az7.

**My choices, unconfirmed:**
- Default seeds go from 200 to 500 per seeded test.
- The soak's options are `--minutes` (default 30), `--jobs` (default the CPU count), `--start` (default drawn from the clock and printed), `--out` (default `soak-out`), then the test files. The default files are those that call `gen.check`.
- Each parallel run takes blocks of 200 seeds, and `<out>/summary.txt` lists every block's first and last seed.

**Background.** `gen.check` runs seeds 1 to `gen.SEEDS` (200), or `QFR_SEED` alone [E1][E2]. Each file guards its coverage checks with its own test of `QFR_SEED`, after `gen.check` returns [E5]. Tests that expect a failure on a fixed seed clear only `QFR_SEED` [E6]. `scripts/test.sh` sets up the hermetic environment, runs the suite, then the type check [E3]. Seeded files take 0.2 to 14.7 s each, 43 s together [E4].

## The edit

### Commit 1: Pick the seed range from the environment

`gen.check` takes `QFR_SEED_START` (default 1) and `QFR_SEEDS` (default `gen.SEEDS`, now 500); `QFR_SEED` still wins over both. A failure message keeps its replay hint and names the range. `gen.default_range()` says whether the run is on the default seeds. Every coverage guard listed in E5 calls it instead of reading `QFR_SEED`. In `test/test_gen_journal.lua` and `test/test_sim_kill.lua`, the tests that pin a seed or a count clear all three variables, and follow `gen.SEEDS` and the new failure prefix.

### Commit 2: Run the suite hermetically without the type check

`scripts/run-tests.sh [files...]` takes everything in `scripts/test.sh` but the type check: its own temp tree, the exports, `nvim`, and nvim's exit status. `scripts/test.sh` runs it, keeps the status, runs the type check and exits with the status.

### Commit 3: Soak the seeded tests for a set time

`scripts/soak.sh` runs `--jobs` parallel `scripts/run-tests.sh <file>` calls, each with the next block's `QFR_SEED_START` and `QFR_SEEDS`, until `--minutes` pass. A run stops at its first failure. Its whole output goes to `<out>/failures/<file>-<first seed>.txt`, after a first line `soak: file=<path> seeds=<first>-<last>`. At the deadline it waits for running blocks, writes `<out>/summary.txt`, prints the result line and exits. It writes nothing outside `<out>` and temp directories.

## Verify

### Tests

```sh
QFR_SEED_START=1000 QFR_SEEDS=5 scripts/test.sh test/test_sim_writer.lua test/test_gen_journal.lua test/test_sim_kill.lua
```
→ exit 0

```sh
scripts/soak.sh --minutes 1 --jobs 2 --out /tmp/soak-check
```
→ exit 0

- [ ] (commit 1) `gen.check` on seeds 7 to 9 calls the property with exactly 7, 8 and 9. `QFR_SEED=4` calls it with 4 alone, whatever the range says. A failure names its seed and the range.
- [ ] (commit 2) `scripts/test.sh` exits with the suite's status and still prints the type check's output.
- [ ] (commit 3) Two soaks with the same `--start` and one job cover the same seeds in the same order.

### Manual

- [ ] (commit 3) On a branch where `log.append` skips its fsync, `scripts/soak.sh --minutes 2` exits 1. It leaves a failure file whose replay line, run alone, fails the same way.
- [ ] (commit 3) While a soak runs, your real `stdpath('data')` and the repo stay unchanged (`git status` is clean).

## Do not

- Do not let two parallel runs share a data, state or work directory. Swap files and lock folders collide, and a failure then looks like a plugin race.

---

## Evidence

### Code

**E1.** `test/gen_journal.lua` `M.check` runs seeds 1 to `M.SEEDS`, or `QFR_SEED` alone when it is set and not empty, and stops at the first failure.

**E3.** `scripts/test.sh` creates the throwaway data, state and work directories, runs `test/run.lua` in `nvim --headless --clean`, then `scripts/typecheck.sh`.

**E4.** Measured 2026-11-29, each file run alone with `scripts/test.sh`'s environment exported and `nvim --headless --clean -c 'lua dofile("test/run.lua")'`: from 0.2 s (`test_sim_lock.lua`) to 14.7 s (`test_sim_journal.lua`), 43 s for the twelve files that call `gen.check`.

**E6.** `test/test_gen_journal.lua` `with_seed_env` and the seed-failure test in `test/test_sim_kill.lua` save and clear `QFR_SEED` alone, then expect seed 3, seed 4 or 200 calls.

### Lists

**E2.** `test/gen_journal.lua` runs 200 seeds by default: `grep -c '^M.SEEDS = 200$' test/gen_journal.lua` → prints `1`, after prints `0`

**E5.** Coverage guards that read `QFR_SEED` themselves:
```sh
rg -c --sort path "vim.env.QFR_SEED or ''\) == ''" test/
```
```expect
test/test_sim_adopt.lua:2
test/test_sim_fds.lua:1
test/test_sim_freeze.lua:1
test/test_sim_journal.lua:3
test/test_sim_kill.lua:1
test/test_sim_lock_file.lua:1
test/test_sim_power.lua:1
test/test_sim_writer.lua:1
```
