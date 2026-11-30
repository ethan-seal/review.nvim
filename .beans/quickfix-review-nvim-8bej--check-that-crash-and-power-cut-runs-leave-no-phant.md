---
# quickfix-review-nvim-8bej
title: Check that crash and power-cut runs leave no phantom or duplicate comments
status: draft
type: feature
created_at: 2026-11-29T21:45:01Z
updated_at: 2026-11-29T21:45:01Z
parent: quickfix-review-nvim-7rxr
blocked_by:
    - quickfix-review-nvim-5imt
---

## Review

**Decision: In crash and power-cut runs, the files hold only comments of adds that began and did not return failure, each event and comment once.**
- A phantom or duplicate comment fails the run at the pick it appears, and after the final sync.
- An add cut off by a crash or power cut may be in the files or not. An add that returned failure may not: it leaves no whole event line behind [E4] [E5].
- Tests only; the plugin does not change.

| Situation | What you'll see |
|---|---|
| The files hold a comment whose add returned failure, or that no add began | the failed-seed report, then `the files hold "<body>", whose add returned failure` or `…, which no add began` |
| Two events carry one event ID, or two adds one comment ID | `event ID <eid> logged twice` or `comment ID <id> added twice` |
| A run adds one body twice | `the body "<body>" was added twice` |
| The default seeds never reach a cut-off add that landed or was lost, or a failed add | `faults: crash alone never reached: <names>` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** edits and deletes surviving crashes, and the between-step check seam (both epic quickfix-review-nvim-7rxr); the crash and power kinds, quickfix-review-nvim-5imt. A short write or failing fsync is not simulated (Why it holds).

**My choices, unconfirmed:** the messages above; the coverage names `in-flight add landed`, `in-flight add lost`, `add returned failure`, required of `crash` alone.

**Background.** `check.add` records a body only when the add returned success, so no run knows which adds began or failed [E1]. The kill and power runs only require each acknowledged body in the files [E2], and the oracle skips an add of a comment ID it already holds, so an extra comment or a repeated event shows in none [E3]. Only the writer test checks every event ID for repeats [E6].

## The edit

### Commit 1: Check what the files hold against the adds that began and failed

A record of each add's start and failure in the run's context, and one check of the files against it.
- `check.add` records the body as begun before its first file call, and as failed when `store.add` returns false, not when the actor dies inside it (Rule R1). It raises when a body is begun twice.
- `check.check_no_phantoms(S, ctx)` decodes each complete line of every segment straight from the simulator's bytes, as `gen.oracle` does, never through `log` or the reducer, and raises on an add event whose body is not begun or is failed, on an event ID twice across all segments (headers have none), and on a comment ID in two add events. It returns the in-flight bodies found, those missing, and the failed adds.
- `check.check_acked` calls it first, so every run that ends there is checked. The other properties' own exactness checks stay.

### Commit 2: Check the files at every pick of a fault run

The `faults` run registers `check_no_phantoms` through the between-step check seam (epic quickfix-review-nvim-7rxr), undone at the run's end, reading S's files only (Rule R2). After its final sync it adds the three coverage names from what the check returned, and `crash`'s required list in `test/sim_faults.lua` gains them.

## Why it holds

**Property.** At every pick and at the end, each add event in the files is of a body begun and not failed, and each event and comment ID appears once. *In flight*: begun, neither acked nor failed.

- **Rule R1, begun before the first call.** A crash can land the event before the add returns, so a body is begun before any file call of its add. Failed means returned failure only: an add that never returned is in flight, not failed.
- **Rule R2, read without a call.** The check reads `S.paths` and `S.files`, never `S.fs`: a listing or stat makes the clock tick and could yield, so a check at every pick would change the interleavings.

**Not covered:** an add that returns failure after a short write that stopped one byte before the event's newline: the next append supplies the newline and the event lands [E5]. No simulated call does this [E7].

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_check.lua test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) test_sim_check phantoms: planted segments hold the body of a failed add, then a body never begun → each raises with its message; a begun body that never returned, a torn tail, and an unreturned body absent → none raises, and the counts returned match.
- [ ] (commit 1) test_sim_check duplicates: one event ID twice, with two bodies; one comment ID in two add events with two event IDs → each raises; one body begun twice raises in `check.add`.
- [ ] (commit 2) A run whose actor appends the event of a body never begun to segment 1 at its third file call fails at the next pick, before the actor's fourth call.
- [ ] (commit 2) Over the default seeds, `crash` alone reaches `in-flight add landed`, `in-flight add lost` and `add returned failure`.

### Manual

- [ ] (commit 2) In `lua/review/store/sync.lua`, return `nil` from `mutate_at` after a successful `journal.append`. `faults` fails naming a body whose add returned failure. Then make `log.append` write its data twice. `faults` fails on `logged twice`.

### Code review

- Each rule holds in the finished code: the begun record precedes the add's first call, and the check makes no `S.fs` call.

## Other steps

- [ ] (commit 1) Put the property and rules R1, R2 in a comment beside `check_no_phantoms`; list `test/test_sim_check.lua` in `test/run.lua`.

## Do not

- Do not count an add that never returned as failed: the check would fail every crash whose append landed (Rule R1).
- Do not list the segments with `segment.list` or `S.fs`: it moves the clock (Rule R2).
- Do not allow a failed add's event in the files: it is a finding, filed first as its own bug.

---

## Evidence

### Code

**E1.** `sim_check.lua` `check.add` pushes the body onto `ctx.acked` only when `store.add` returns true, and records nothing when it returns false or the actor dies.

**E2.** `test_sim_kill.lua` and `test_sim_power.lua` end by `check.check_acked` (every acknowledged body is in the files) and by comparing a synced store with the oracle's comments; neither compares a file's comment with the adds begun.

**E3.** `gen_journal.lua` `gen.oracle` ignores an add whose comment ID is live or deleted.

**E4.** `sync.lua` `mutate_at` returns the add's result only when `journal.append` reported success, or `landed` of every event; otherwise it returns nil, so an add returns failure only when `log.append` landed fewer events than the add has, and a lock or open failure never reaches the append.

**E5.** `log.lua` `log.append` counts a short write's landed events by the newlines written, and an add has one event ending in the only newline, so a short write returns landed 0; a failed fsync or close returns landed of all, which `mutate_at` treats as success.

**E6.** Only the writer test checks event IDs for repeats across the files (`test_sim_kill.lua` checks the events of one append): `rg -l 'event ID .* logged twice' test` → prints `test/test_sim_writer.lua`

**E7.** `sim_fs.lua` `fs.write` returns the whole length, and `fs.fsync` and `fs.close` return true, always; the only partial write is `S.kill`'s, whose actor never resumes.
