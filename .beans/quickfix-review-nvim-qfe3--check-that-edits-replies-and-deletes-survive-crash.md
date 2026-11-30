---
# quickfix-review-nvim-qfe3
title: Check that edits, replies and deletes survive crashes and power cuts
status: draft
type: feature
created_at: 2026-11-29T21:47:38Z
updated_at: 2026-11-29T21:47:38Z
parent: quickfix-review-nvim-7rxr
blocked_by:
    - quickfix-review-nvim-5imt
    - quickfix-review-nvim-8bej
---

## Review

**Decision: Crash and power-cut runs also edit, reply to and delete comments, and fail when an operation that returned success is missing from the files.**
- Durability of acknowledged writes, checked at every scheduler step, not only at the end.
- A Neovim operates only on comments it added. An operation a crash or power cut cut off may or may not be in the files.
- Tests only: the plugin does not change.

| Situation | What you'll see |
|---|---|
| The files lack an acknowledged operation, or show one not yet started | the failed-seed report of quickfix-review-nvim-5imt, then `comment "<body>": the files hold <state>; its operations allow <states>` |
| An operation answers missing for a live comment | the same report, then `comment "<body>": an operation answered missing, but its operations leave it live` |
| The default seeds never reach a required situation | `faults: crash alone never reached: <names>` (likewise `power`) |

**Breaks or can't be undone:** nothing.

**Not in this bean:** phantom and duplicate comments, quickfix-review-nvim-8bej; syncs showing acknowledged adds, quickfix-review-nvim-s5r8; the check seam (epic quickfix-review-nvim-7rxr). Re-anchoring, restore, clear, approve: not planned.

**My choices, unconfirmed:**
- A step is an add, sync, edit, reply or delete, two, one, two, two and one in eight; an edit sets a new body, in one of three a new type.
- The failure texts.
- Required names: `crash in edit`, `crash in reply`, `crash in delete` for `crash`; `cut after edit`, `cut after reply`, `cut after delete` for `power`.

**Background.** Only the journal test edits and deletes, with no crash, and no simulated run replies [E6] [E7]. `check.add` records an acknowledged add's body, and `check_acked` requires it among the live comments [E1], which an edited or deleted comment breaks. `gen.oracle`, the runs' fold of the files, has no reply [E2]. `store.edit`, `store.reply` and `store.remove` answer with a status or a count [E3], and each appends one event before returning, durably [E4]. This bean builds on the `faults` run (quickfix-review-nvim-5imt), `check.add` recording begun adds (quickfix-review-nvim-8bej) and `S.observe`.

## The edit

### Commit 1: Fold reply events in the oracle

`gen.oracle` appends a reply to the live comment it names, as the plugin's reducer does [E5]: a `replies` list of `{ eid, ts, author, kind, text }`. It ignores a reply to an unknown or deleted id, an invalid turn (a string `eid`, a finite number `ts`, author `user` or `agent`, kind `reply` with non-empty text, or a user's `approve` or `unapprove` with optional string text), and one whose `eid` the comment's turns already hold. No other fold changes.

### Commit 2: A ledger of operations on comments

`check.ledger()` in `test/sim_check.lua` keeps, for each comment of a run, the states its operations allow: deleted, or live with a body, a type and the replies' authors, kinds and texts in order. A comment is known by its id, until it has one by its add's body.
- `begin(slot, op)` before the store call (an add, edit, reply or remove) returns a token. `finish(token, result)` takes the call's result and raises when no allowed state is left.
- `named(token, id)` gives an acknowledged add's id; `owned(slot)` lists the ids a slot may operate on.
- `check(comments)` takes the oracle's comments and raises when a comment's state is not allowed.

Applied (`true`, `'edited'`, `'unchanged'`, `'replied'`, a remove of 1 or more) keeps the live states, changed by the operation. Missing (`'missing'`, a remove of 0) keeps those not live. Anything else (`false`, `nil`), and an operation never returned, keeps the states as they were and each changed.

### Commit 3: Edits, replies and deletes in the fault run

The `faults` run's workload also edits, replies to and deletes the comments of its slot. Every store call it makes, and every add, goes through the ledger (`begin`, then `finish`, then `named` for an add whose id the Neovim read from its own comments). With a ledger, `check.add` records its add there and not in `ctx.acked`; snapshots are still checked.
- The run registers one observer through the between-step check seam, undone when it ends: it folds the files and calls `check`, only when a segment's inode or length or the ledger changed since the last fold. It makes no `S.fs` call (Rule R2 of quickfix-review-nvim-8bej). After the last sync, `check` runs once more on `check_acked`'s fold.
- The required lists of `crash` and `power` in `test/sim_faults.lua` gain the names in My choices.

## Why it holds

**Property.** At every pick and at the end, each comment the workload added shows a state its operations allow: every operation that returned success is in, in order, and no operation shows before it began.

- **Rule R1, one owner.** Only the slot that added a comment operates on it, and a restart begins after its slot's Neovim died, so the comment's events land in the order its operations began.
- **Rule R2, the answer decides.** An applied answer says the comment was live and the operation landed; a missing answer says it was not live. Everything else, a refusal included, may have landed, and so may an operation that never returned. A crash or a cut keeps what was written, whole or torn, so a landed operation is never lost later [E4].
- **Rule R3, in flight from before the first call.** `begin` precedes the operation's first file call and `finish` follows its last, in one resume of the actor, so no pick falls between a landed event and the ledger knowing it began.

Worked case: one comment, an edit to `B` acknowledged, then a reply `r` started and cut by a power loss.
```
add "A"           allowed { live A }
edit B returns    allowed { live B }
reply r begins    allowed { live B, live B + r }
power cut         the files hold live B + r, or live B: both pass
```
A file holding live A fails at the edit's return.

**Not covered:** a refused operation that landed, and operations on a comment by a Neovim that did not add it.

## Verify

### Tests

```sh
scripts/test.sh test/test_gen_journal.lua test/test_sim_check.lua test/test_sim_faults.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) oracle replies: a segment with an add, two replies (user, agent), a reply with a repeated `eid`, with an unknown id, with a deleted id, an empty text and an `approve` by the agent → the comment holds the two turns in order, and `reduce` on the same events gives the same record.
- [ ] (commit 2) ledger by hand: an acknowledged edit, then the old body in the files → `check` raises; an edit in flight → the old and the new body both pass; a new body before the edit began → raises.
- [ ] (commit 2) ledger by hand: an acknowledged delete with the comment still live raises; a reply acknowledged then missing, or two replies in swapped order, raises; a `'missing'` answer for a comment the acknowledged operations leave live raises at `finish`.
- [ ] (commit 3) A run whose actor plants, at its third file call, the edit event of a comment it never edited fails at the next pick, naming the comment.
- [ ] (commit 3) Over the default seeds, `crash` alone and `power` alone reach the names in My choices, and a crash in an edit, a reply and a delete leaves each landed in one seed and lost in another.

### Manual

- [ ] (commit 3) In `store.lua`, make `M.remove_if` build no delete event but still return the count. `faults` fails naming a comment whose acknowledged delete is not in the files. Time `scripts/test.sh test/test_sim_faults.lua` before and after the commit and judge the cost of the per-pick fold.

### Code review

- Each rule holds in the finished code: `begin` precedes the first file call of its operation, and the observer makes no `S.fs` call.

## Other steps

- [ ] (commit 2) Put the property and rules R1–R3 in a comment by `check.ledger`.

## Do not

- Do not treat a refused operation as not landed: a failed lock or write may still leave its event (Rule R2).
- Do not make a store call outside the ledger: an unrecorded edit shows as a state nobody started.
- Do not let a Neovim operate on another's comment; the order of events is then not its program order (Rule R1).

---

## Evidence

### Code

**E1.** `sim_check.lua` `check.add` pushes the body of an add that returned success onto `ctx.acked`, and `check_acked` raises unless each such body is among the oracle's live comments.

**E2.** `gen_journal.lua` `gen.oracle` folds `add`, `update` and `delete` events only, so a `reply` event changes no comment.

**E3.** `lua/review/store.lua` `M.edit` returns `'edited'`, `'unchanged'`, `'missing'` or nil, `M.reply` `'replied'`, `'missing'` or nil, and `M.remove` a count (0 for no such comment) or nil.

**E4.** `log.lua` `log.append` fsyncs before it returns, and `sim_fs.lua` `S.power_loss` keeps for certain only what was fsynced, so an acknowledged event survives a cut.

**E5.** `lua/review/reduce.lua` `handlers.reply` ignores an unknown id, an invalid turn and a repeated `eid`, and otherwise appends `{ eid, ts, author, kind, text }` to a copy of the comment's `replies`.

### Lists

**E6.** Only `test_sim_journal.lua` calls `store.edit` or `store.remove` in a simulated test: `rg -l 'store\.(edit|remove)\(' test/test_sim_*.lua` → prints `test/test_sim_journal.lua`

**E7.** No simulated test calls `store.reply` or `store.respond`: `rg -c 'store\.(reply|respond)\(' test/test_sim_*.lua` → exit 1
