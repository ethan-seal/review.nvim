---
# quickfix-review-nvim-b2in
title: Draw every faults-run choice from one source that records and replays a tape
status: draft
type: task
tags:
    - refactor
created_at: 2026-11-29T21:48:03Z
updated_at: 2026-11-29T21:48:03Z
parent: quickfix-review-nvim-9vd3
blocked_by:
    - quickfix-review-nvim-mjua
---

## Review

**Refactor: the `faults` run takes one per-run source, `src`, and builds every generator with `src:rng(name, seed)`; the source records the draws as a tape and replays one.**

**For:** @SEARCH@, which hill-climbs tapes, and the shrink epic quickfix-review-nvim-en21, which shortens a failing run's tape. Both need every choice of a run in one list they can edit and play back.

**Not in this bean:** the search, its scores and its tape files, @SEARCH@; shrinking, quickfix-review-nvim-en21; the journal, writer, reader and adopt runs, @RUNS@.

**Terms:** *stream*: one named generator of a run. *Tape*: the values each stream of a source returned, in order.

**Background**: a run builds its generators as `gen.rng(seed * K + c)`, one per part of the run, and hands the scheduler's to `sim_fs.new` [E2]. `Rng:int` is the only method that advances a generator; `pick` and `hex` call it [E1][E3], so a record of `int` is a record of every draw. Nothing records them, and the seed is the only way to run again. After quickfix-review-nvim-5imt and quickfix-review-nvim-mjua, the `faults` run in `test/sim_faults.lua` is the one run of every fault, and quickfix-review-nvim-sssq's restarts build generators while it runs.

## The edit

### Commit 1: A source of generators that records and replays

`test/tape.lua` is the source of one run's generators, seeded or replaying.
- `tape.seeded(seed, opts)`: `src:rng(name, stream_seed)` returns `gen.rng(stream_seed)` itself, or with `opts.record` a generator with the same draws that records them. `src.seed` is `seed`.
- `tape.replay(streams)`: `src:rng(name, _)` ignores the seed. A draw `int(lo, hi)` returns the stream's next recorded value `v` as `lo + (v - lo) % (hi - lo + 1)`, or `lo` once the stream has no more, or has none. `src.seed` is `0`.
- `src:tape()` returns `{ [name] = { v = {...}, n = {...} } }`: what each stream returned, in order, and each draw's range size `hi - lo + 1`. A replay always records, so its tape is the draws it made.
- Asking a source for a name twice raises `tape: stream "<name>" taken twice`.

`test/test_tape.lua` joins the suite in `test/run.lua`.

### Commit 2: The faults run draws from a source

`run(src, opts)` in `test/sim_faults.lua` builds every generator it uses, each fault's plan and each restart's included, with `src:rng`. Stream seeds stay today's expressions, with `src.seed` for `seed`; `faults` calls it with `tape.seeded(seed)`. A name says what the stream is (`sched`, `store <slot>`, `start <slot> <k>`, a fault kind's plan) and never how many streams came before it. `S.run` raises `run too long: more than <cap> picks` past a cap of ten times the most picks any run over seeds 1 to 500 takes.

## Why it holds

**Property.** A run is a function of its source: equal sources give equal traces, and a seeded source gives the traces the seed gave before.

- **Rule N1, a stream is found by its name.** A tape is keyed by name, so a replay gives each stream its draws whatever order the streams are asked for in, and a stream added later leaves the others' draws alone.
- **Rule N2, every draw is on the tape.** The run builds no generator outside `src:rng`, reads `src.seed` only as that call's second argument, and takes no draw from `math.random`. A draw off the tape would make a replay differ.
- **Rule N3, every tape runs.** A value is wrapped into its range and a missing one is `lo`, so a mutated or cut tape is a valid run; one that never ends hits the cap.

## Verify

### Tests

```sh
scripts/test.sh test/test_tape.lua test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) test_tape.lua seeded stream: over 1000 mixed `int`, `pick` and `hex` calls, a seeded source's stream gives the draws of `gen.rng(stream_seed)`, recording or not.
- [ ] (commit 1) test_tape.lua replay: a recorded tape replays the same draws; a stream cut short gives `lo` after its end, an absent name gives `lo`, and `int(1, 3)` given `7` returns `1`. A name taken twice raises the message above.
- [ ] (commit 2) `faults` replay: for seeds 1 to 20, replaying the recorded tape of the run gives the same trace and coverage keys; the empty tape and each tape cut to half end, passing every check or raising `run too long`.

### Manual

- [ ] (commit 2) For seeds 1 to 50, the trace listing, the error and the sorted `res.covered` before and after the commit are byte for byte the same (a throwaway runner dumping them per seed, then `diff`).
- [ ] (commit 2) Add a `math.random` draw to the run: the replay check fails; remove it.

### Code review

The `faults` run builds no generator itself: `grep -cF 'gen.rng(' test/sim_faults.lua` → prints `0`

It reads `src.seed` only in `src:rng` calls: `grep -F 'src.seed' test/sim_faults.lua | grep -vc 'src:rng'` → prints `0`

## Other steps

- [ ] (commit 1) Put the property and rules N1 to N3 in a comment at the head of `test/tape.lua`.

## Do not

- Do not name a stream by a counter of streams made so far: a stream added earlier renames every later one and a recorded tape no longer fits (rule N1).
- Do not draw in a score, hook or check from `src` or its streams: its draws would join the tape and shift the run's (rule N2). They use their own generator.

---

## Evidence

### Code

**E1.** `test/gen_journal.lua` `Rng:int` is the only method that advances a generator after `M.rng`'s warm-up, and `Rng:pick` and `Rng:hex` call it.

**E2.** `test/sim_fs.lua` `M.new(rng)` draws the scheduler's pick, a kill's torn write, a freeze's moment and a power cut's torn bytes from `rng`. `S.new_store(rng, ...)` takes its store's random bytes from its `rng`, and `S.plan_clock(rng)` its clock steps from its own, each only with `int` and `pick`.

### Lists

**E3.** Only `test/gen_journal.lua` calls or defines `next` on a generator: `rg -l ':next\(\)' test` → prints `test/gen_journal.lua`
