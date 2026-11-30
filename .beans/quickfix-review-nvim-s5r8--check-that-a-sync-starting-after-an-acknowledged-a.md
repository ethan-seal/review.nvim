---
# quickfix-review-nvim-s5r8
title: Check that a sync starting after an acknowledged add shows it
status: draft
type: feature
created_at: 2026-11-29T21:45:13Z
updated_at: 2026-11-29T21:45:13Z
parent: quickfix-review-nvim-7rxr
---

## Review

**Decision: Fail a simulated run when a sync that starts after an add was acknowledged does not show that add.**
- Read-after-write across Neovims, held in the writer test and the journal test's runs with no git steps. An add is acknowledged once it reports success.
- Today a mid-run sync that misses an acknowledged add passes both tests: the writer compares lists after every actor stops, the journal test compares a sync with the bytes its own reader accepted [E2][E3].
- Tests only: no draws, no file call, same traces.

| Situation | What you'll see |
|---|---|
| A sync succeeds, started after an add was acknowledged, and lacks it, with no delete of it called before the sync returned | `<property>: failed on seed <n> (QFR_SEED=<n> replays it)` and the step `VIOLATION: <actor>'s sync, started after <actor>'s add <id> was acknowledged, does not show it` |
| An acknowledged add is not in its own Neovim's comments | `VIOLATION: <actor>'s acknowledged add "<body>" is not in its comments` |
| The default seeds never hold a sync to another Neovim's acknowledged add | `<property>: no sync was held to an add another Neovim acknowledged` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** crash, power-cut and other fault runs, and journal runs with git steps, which can replace a segment holding acknowledged adds [E5]: not planned. A failed sync is held to nothing. The between-step check seam (epic quickfix-review-nvim-7rxr) is not used: the check runs as each sync returns.

**My choices, unconfirmed:**
- Held: the `two writers` and `it settles` properties, every sync, including those inside an add.
- A comment whose delete was called, even a refused one, is not required.
- The failure texts and the coverage requirement.

**Background.** `sync_data` is where a store reads the journal into the comments `store.all` returns, and it reports failure with false [E1][E7]. The writer actor adds and syncs; the journal actor also edits and deletes [E2][E3]. `store.add` returns true only after the change returned, and no id [E6]. The journal test already wraps `sync.sync_data` once [E4].

## The edit

### Commit 1: Hold every sync to the acknowledged adds in the writer property

`check.acks(S)` in `test/sim_check.lua` is a ledger of a run's acknowledged adds that holds each later sync to them.
- `acked(body)`: called by the acting actor after a `store.add` returned true. Records the id of the comment with that body in the running store's comments, the actor, and the next number of a run-wide counter; none found is a violation.
- `deleting(id)`: called before `store.remove(id)`.
- `enter()` returns a token; `leave(token, shown)` returns a violation text or nil. `watch()` wraps `sync.sync_data` on them and returns the undo; the fixed tests call them directly.
- Counts `cross` (syncs held to another actor's add) and `excused`. The first violation is kept and traced, not raised.

The writer run watches from before its actors start to after its final syncs (main thread, held too). `check` fails on a violation, and over the default seeds on `cross == 0`.

### Commit 2: Hold the journal property without git steps to them

Every journal run whose `opts.kinds` has none of `gen.KINDS.git` (today `it settles`) gets a ledger: `acked` after each add that succeeded, `deleting` before each `store.remove`. `watch` is installed after the run's own `sync.sync_data` wrapper and undone before it is restored. The property fails on `violation`, and over the default seeds on `cross == 0` or `excused == 0`. The other journal properties stay as they are.

## Why it holds

**Property.** The check fails only when a sync that returned success after an add's acknowledgement lacks the add with no delete of it called.

Worked case, one adds, two syncs:
```
two: enter (n=4), reads the journal
one: acked X (n=5)
two: leave (n=6)    X not required: acked after two entered
two: enter (n=7), leave   X required, shown: held
```

- **R1, entry before reads.** `enter` takes its number before any file call of the sync, so an add acknowledged while a sync runs is never required of it.
- **R2, excuse by return.** A delete called before the sync returned excuses the add: it may have landed before the sync read.
- **R3, id from its own memory at the ack.** The ack and the add's last file call fall in one resume of the actor [E8], so no other actor changed its memory since the read-back [E6].

**Not covered:** syncs that return false, and edits.

## Verify

### Tests

```sh
scripts/test.sh test/test_sim_writer.lua
scripts/test.sh test/test_sim_journal.lua
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) ledger by example: after a store's add, a second store's sync replaced by one that returns success without reading leaves `violation` naming the add, and the real sync leaves none; a `leave` with a number taken before `acked` requires nothing; a `deleting` before `leave` excuses the add; a failed sync is not passed to `leave`.
- [ ] (commit 1) property: two stores adding across seals, every sync held to the acknowledged adds, over the default seeds → passes, `cross > 0`.
- [ ] (commit 2) property: `it settles` held the same way → passes, `cross > 0` and `excused > 0`.

### Manual

- [ ] (commits 1, 2) For seeds 1 to 50 of each property, the trace listing before and after the commit is byte for byte the same (a throwaway runner, then `diff`).
- [ ] (commits 1, 2) Break `sync_data` to skip `journal.read_tail` for a store that holds the lock: the writer property fails on some default seed with the first row's message. Revert.

### Code review

- [ ] Each rule holds in the finished code, and the wrapper makes no file call and draws from no generator.

## Other steps

- [ ] (commit 1) The property and rules go in a comment by `check.acks` in `test/sim_check.lua`.

## Do not

- Do not compare with the bytes or the oracle: that is the existing check; this one is the acknowledgements.
- Do not read through `store.all` in the check: it makes file calls, which move the seed's interleaving (R1).
- Do not require an add the sync saw no entry after, or one with a delete called before the sync returned (R1, R2).
- A seed that breaks it on today's code is a plugin bug until shown otherwise: stop with the seed and file the bug first; never narrow the check.

---

## Evidence

### Code

**E1.** `sync.lua` `sync_data` reads the journal tail or loads it again and returns false when a read fails; `sync` and `mutate_at` call it through the module table, so a replacement of `sync.sync_data` sees every sync of every store, the ones inside a change too.

**E2.** `test_sim_writer.lua` compares each store's list with the acknowledged bodies once, in `check` after the run and the final syncs; its actors call `store.add` and `store.all` and never delete.

**E3.** `test_sim_journal.lua` actors call `store.add`, `store.edit` and `store.remove`; after a sync that did not reload it compares the comments with those of the bytes its reader accepted, never with what was acknowledged.

**E4.** `test_sim_journal.lua` wraps `sync.sync_data` once and restores it by assignment: `rg -c 'sync\.sync_data = ' test/test_sim_journal.lua` → prints `2`

**E5.** `gen_journal.lua` draws git steps (`replace_current`, `replace_next`, `remove_next`, `headerless_next`, `rewrite_tail`) apart from the Neovim ones; `NEOVIM_ONLY` is used by one journal property: `rg -c 'NEOVIM_ONLY' test/test_sim_journal.lua` → prints `2`

**E6.** `store.lua` `add` returns true only after `mutate_at` returned, with no id; `mutate_at` reads back what it appended (`data()` after `journal.append`) before the lock is released, so the added comment is in the adding store's `view.comments()`.

**E7.** `view.lua` `comments()` is the list `store.all` returns after its sync; each comment in it has `id` and `body`.

**E8.** `sim_fs.lua` `turn` parks an actor before each fs call, and `S.run` resumes one actor at a time up to its next call, so an add's last call and what follows it in the actor run with no other actor between; on the main thread `turn` returns at once.
