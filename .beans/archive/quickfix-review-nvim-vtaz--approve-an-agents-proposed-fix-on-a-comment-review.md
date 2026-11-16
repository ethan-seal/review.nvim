---
# quickfix-review-nvim-vtaz
title: 'Keep every reply on a comment as a turn: the reply event, state version 4 and the store'
status: completed
type: feature
priority: normal
created_at: 2026-11-08T05:25:33Z
updated_at: 2026-11-16T23:36:32Z
parent: quickfix-review-nvim-fvlq
blocked_by:
    - quickfix-review-nvim-3dvf
---

## Review

**Decision: a comment keeps every reply as its own journal entry, and approving is a user reply of kind `approve`.**
- Event sourcing: replies are appended, never rewritten.
- `qfr.lua respond` adds an answer instead of replacing the last one.
- A comment is approved while its last turn is a user `approve`; any later turn ends it.
- No command approves yet. The first open after upgrading replays the journal once [E8].

| Situation | What you'll see |
|---|---|
| the agent runs `qfr.lua respond <id> <text>` twice with different text | the float and the markdown export show `Response: <first>`, then `Response: <second>`; the quickfix row and `qfr.lua export`'s `response` show the second |
| the agent repeats its last answer word for word | a second `Response:` with the same text; exit 0 |
| two branches each add a reply to one comment, then merge | both replies, in file order |
| a comment deleted and restored | its replies come back with it [E1] |

**Breaks or can't be undone:** an older version of the plugin ignores reply entries [E5], so it shows only the answer it last saw and no approvals. In Lua, a record from `require('quickfix-review').comments()` has no `response` for an answer written after this change; the help documents that field [E3].

**Not in this bean:** reading every view through turns (quickfix-review-nvim-3dvf); `:ReviewApprove` (quickfix-review-nvim-mi0i); labels for user turns, the approved marks, `qfr.lua approved` and the docs (quickfix-review-nvim-45i7)

**My choices, unconfirmed:**
- until quickfix-review-nvim-45i7, the float and the markdown export print each agent answer as its own `Response:` line and nothing for a user turn.

**Background.** Today `store.respond` (`lua/quickfix-review/store.lua`) overwrites a comment's one `response` with an `update` event. The turn shape, state version 4 and the approve rule are the Shared data of epic quickfix-review-nvim-fvlq; this bean implements them.

## The edit

### Commit 1: Add the reply event, state version 4 and store.reply

A `reply` journal event appends one turn to a live comment; a comment's `replies` list only ever grows.

- **Event:** `{ op = 'reply', id, author, kind, text }`; the turn takes the event's `eid` and `ts`.
- **Reducer** (`lua/quickfix-review/reduce.lua`): a `reply` is ignored as `'invalid'` when it breaks the epic's turn shape, `'unknown'` when the id is not live (as `update` [E6]), `'duplicate'` when a turn with its `eid` is already there. Otherwise the record is replaced by a copy with a new `replies` list, as `update` replaces it [E2]. `reply` joins `update` in `event_ids` [E7] and in the header comment's rules. `STATE_VERSION` becomes 4 [E4].
- **Record** (`lua/quickfix-review/store/record.lua`): `normalize` keeps `replies` [E9], well-formed turns only, in order. `turns(c)` is the legacy response's turn, then `replies`. `turn_line` gives no line for a user turn, and the float and markdown export print none.
- **Store:** `store.reply(id, author, kind, text)` writes one event and returns `'replied'` (every call writes, even one repeating the last turn), `'missing'`, or nil and a reason. `respond` and `set_approve` call it.

### Commit 2: Keep every qfr.lua respond answer as a reply turn

`respond` becomes the agent's way to add a reply turn. `store.respond(id, text)` is `store.reply(id, 'agent', 'reply', text)`, returning `'responded'` for `'replied'` [E10] and every other result as it is, so `lua/quickfix-review/cli.lua` is untouched. It no longer writes `response`. The respond tests in `test/test_comments.lua` that assert `update` events and `c.response` are rewritten to assert turns.

### Commit 3: Approve a comment with a user approve turn

Approval is a question asked of a comment's turns, never a stored field.

- `record.is_approved(c)`: true exactly when the last of `turns(c)` is a user `approve`; re-exported from `store`. quickfix-review-nvim-mi0i and quickfix-review-nvim-45i7 read approval only through it.
- `store.set_approve(id, on)`: on appends a user `approve`, or returns `'no_reply'` without writing when the last turn is not the agent's (an approved comment included). Off appends a user `unapprove`, or returns `'unchanged'` when the comment is not approved. A written approve or unapprove returns `'replied'`; `'missing'` and nil with a reason are as in `store.reply`.

## Verify

### Tests

The reply and approval tests pass.
```sh
scripts/test.sh test/test_reduce.lua test/test_persistence.lua test/test_comments.lua test/test_cli.lua
```
→ exit 0

The whole suite still passes.
```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) reducer (`test/test_reduce.lua`): a `reply` appends a turn; the same event applied twice leaves one; a reply to an unknown or trashed id is ignored; an agent `approve` is `'invalid'`; the record held before the reply is not modified; `by_id stays equal to a rebuild after every op` holds with `reply` events in its list.
- [ ] (commit 1) merge: two replies to one comment written in different segments (as two merged branches would) → both appear, in file order.
- [ ] (commit 1) reload: replies survive a reload from the journal and from a checkpoint, and survive delete then restore; a checkpoint with `state_v = 3` is not loaded.
- [ ] (commit 1) views: a comment with two agent turns and a user turn between them → the float holds two `Response:` lines, the markdown export two ` | Response: ` parts, the quickfix row the second answer's first line, and nothing for the user turn.
- [ ] (commit 2) two responds (`test/test_cli.lua`): `respond` twice with different text → the record has two agent turns and `export`'s `response` is the second text; the same text a third time exits 0 and adds a third turn.
- [ ] (commit 3) approve cycle: `respond`, `store.set_approve(id, true)` → approved; `respond` again → not approved; approve again → approved; `store.set_approve(id, false)` → not approved, and the journal holds every one of these events.
- [ ] (commit 3) no reply: approving a comment with no agent turn returns `'no_reply'` and writes no event; a record with only a legacy `response` can be approved.

### Manual

- [ ] Put `STATE_VERSION` back to 3, run `scripts/test.sh test/test_persistence.lua` → the reload test fails on its `state_v = 3` checkpoint; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

`lua/quickfix-review/reduce.lua` is at state version 4.
```sh
grep -cF "M.STATE_VERSION = 4" lua/quickfix-review/reduce.lua
```
→ prints `1`

`lua/quickfix-review/store.lua` no longer writes a response field.
```sh
grep -cE "set = \{ ?response" lua/quickfix-review/store.lua
```
→ prints `0`

- Approval is derived from the last turn everywhere: no code reads or writes an `approved` field on a record.
- The reply handler copies the record and its `replies` list; nothing changes a list another state holds.

## Do not

- Do not append to a record's `replies` list in place: a record that an earlier state or a caller holds would change silently [E2].
- Do not write turns with `update` and `set = { replies = … }`: two branches doing that are last-writer-wins, where two `reply` events merge as both turns.
- Do not leave `STATE_VERSION` at 3: a checkpoint an older plugin wrote would hide every reply until a full reload [E8].
- Do not keep writing `response`: it is read for old records only.

---

## Evidence

### Code

**E1.** A restored comment is the record that was trashed:
1. `lua/quickfix-review/store.lua` `M.restore` puts the trashed record, whole, in the `restore` event as `comment`.
2. `lua/quickfix-review/reduce.lua` `handlers.restore` inserts that `comment` as the live record.

**E2.** `lua/quickfix-review/reduce.lua` `handlers.update` builds a new record and puts it in `comments` and `index.by_id` in place of the old one, which it never changes.

**E3.** `doc/quickfix-review.txt` documents `response` as a field of each record `require('quickfix-review').comments()` returns.

### Lists

**E4.** `lua/quickfix-review/reduce.lua` is at state version 3.
```sh
grep -cF "M.STATE_VERSION = 3" lua/quickfix-review/reduce.lua
```
→ prints `1`

**E5.** `lua/quickfix-review/reduce.lua` ignores an op with no handler as 'unknown op'.
```sh
grep -cF "if not handler then return state, 'unknown op' end" lua/quickfix-review/reduce.lua
```
→ prints `1`

**E6.** `lua/quickfix-review/reduce.lua` update returns 'unknown' for an id that is not live.
```sh
grep -A3 -F "function handlers.update(state, ev)" lua/quickfix-review/reduce.lua | grep -c "return 'unknown'"
```
→ prints `1`

**E7.** `lua/quickfix-review/reduce.lua` event_ids notes the id of an update as it does a delete's.
```sh
grep -cF "elseif op == 'delete' or op == 'update' then" lua/quickfix-review/reduce.lua
```
→ prints `1`

**E8.** `lua/quickfix-review/store/checkpoint.lua` rejects a checkpoint of another state version.
```sh
grep -cF "if doc.state_v ~= reduce.STATE_VERSION then return nil, 'stale state_v' end" lua/quickfix-review/store/checkpoint.lua
```
→ prints `1`

**E9.** `lua/quickfix-review/store/record.lua` KNOWN lists response but not replies.
```sh
grep -A3 -F "local KNOWN = {" lua/quickfix-review/store/record.lua | grep -cE "response = true|replies = true"
```
→ prints `1`

**E10.** `lua/quickfix-review/store.lua` respond returns 'responded'.
```sh
grep -A10 -F "function M.respond(id, text)" lua/quickfix-review/store.lua | grep -c "'responded'"
```
→ prints `1`
