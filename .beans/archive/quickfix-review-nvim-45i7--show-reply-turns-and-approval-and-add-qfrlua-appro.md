---
# quickfix-review-nvim-45i7
title: Show reply turns and approval, and add qfr.lua approved
status: completed
type: feature
priority: normal
created_at: 2026-11-14T19:03:00Z
updated_at: 2026-11-17T00:30:04Z
parent: quickfix-review-nvim-fvlq
blocked_by:
    - quickfix-review-nvim-vtaz
    - quickfix-review-nvim-mi0i
---

## Review

**Decision: show every reply and approval wherever a comment is shown, and give agents a command listing the approved comments.**
- The float, quickfix list, markdown export, `:ReviewHistory` and `qfr.lua export` show them.
- The README and help document `:ReviewApprove` and the reply-and-approve workflow.
- The quickfix row's ` | Response: <first line>` stays as it is.

| Situation | What you'll see |
|---|---|
| a comment with replies, in the float or the markdown export | one line per turn: `Agent: <text>`, `You: <text>`, `You: approved`, `You: approval withdrawn`; the last two end `: <text>` when the turn has text |
| an approved comment in the quickfix list or the markdown export | its quickfix row starts `[approved] `; its markdown line reference ends ` (approved)`; each follows the outdated mark, if any |
| `:ReviewHistory` over a comment with replies | each reply is a row ending `<author> <kind>`, plus `: <short text>` when it has text |
| `qfr.lua export`, `qfr.lua approved` | each comment gains `replies` (an array of `{ author, kind, text, ts }`, `[]` when none) and `approved` (true or false); `approved` prints only the approved comments, `[]` when none |

**Breaks or can't be undone:** the float and the markdown export label an agent's answer `Agent:` where they said `Response:`, so anything reading the markdown export for `Response:` must follow. `qfr.lua export` only gains fields.

**Not in this bean:** storing turns and the approve rule (quickfix-review-nvim-vtaz); the accessors every view reads turns through (quickfix-review-nvim-3dvf); the `:ReviewApprove` command, only documented here (quickfix-review-nvim-mi0i); `qfr.lua fixes` and the fix-commit step of the workflow (quickfix-review-nvim-2vm3).

**My choices, unconfirmed:**
- the markdown export marks approval with ` (approved)`, as it marks an outdated comment [E3];
- an outdated and approved comment shows the outdated mark first;
- the help gets a new section for `qfr.lua`, which it does not mention today [E7].

## The edit

### Commit 1: Extract the comment's JSON row and the array writer from qfr.lua export

One JSON shape for a comment and one writer of a JSON array to stdout, shared by every `qfr.lua` command that prints comments. Both live in `lua/quickfix-review/cli.lua`.

- `qfr.lua export` prints byte for byte what it prints today [E1], and keeps its read-or-fail step.
- The writer prints `[]` for an empty list, and the comment explaining that guard moves with it [E2].

### Commit 2: Show reply turns and approval in the float, quickfix list, markdown export and history

A turn's display line and an approved mark, each defined once.

- **Turn line**: `record.turn_line` (`lua/quickfix-review/store/record.lua`) returns a line for every turn, user turns included: the lines in the table's first row. Its callers in the float and the markdown export stay untouched.
- **Approved mark**: the quickfix row (`lua/quickfix-review/store/view.lua`) and the markdown line reference (`lua/quickfix-review/export.lua`) gain the marks in the second row, next to the outdated marks [E3] [E4].
- **History**: in `lua/quickfix-review/history.lua`, a `reply` event's row carries the text in the third row in the column an update's changes use [E5], its text shortened as those values are.

### Commit 3: Add replies and approved to qfr.lua export, and the approved command

- The comment's JSON row gains `replies`, in turn order, and `approved`; `response` stays, as the latest agent text.
- `qfr.lua approved`, a fourth command [E6], takes no arguments, reads the review as `export` does and fails the same way, and prints the comments `store.is_approved` accepts. The usage text and the file's header comment list it.

## Verify

### Tests

the display and CLI tests pass.
```sh
scripts/test.sh test/test_comments.lua test/test_qf_window.lua test/test_cli.lua
```
→ exit 0

the whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

Commit 1 adds no tests: the existing CLI tests, the empty export among them [E9], pass unchanged.

- [ ] (commit 2) turn lines: a comment with an agent reply, a user reply, an approve with text and an unapprove → the float and the markdown export show the four lines, in order.
- [ ] (commit 2) approved marks: an approved comment's quickfix row starts `[approved] ` and its markdown line reference ends ` (approved)`; an unapproved one has neither; an outdated approved one has the outdated mark first.
- [ ] (commit 2) history: an agent reply and a textless approve → `:ReviewHistory` rows end `agent reply: <text>` and `user approve`.
- [ ] (commit 3) export fields (`test/test_cli.lua`): `respond` twice, then approve → `export` has two agent turns and an approve in `replies`, `approved: true`, and `response` is the second text; a comment with no turns has `"replies":[]` and `approved: false`.
- [ ] (commit 3) approved command: `respond`, approve → `approved` prints that comment alone; `respond` again → it prints `[]`; an extra argument → exit 2.

### Manual

- [ ] (commit 3) Negative check: make `approved` print every comment, run `scripts/test.sh test/test_cli.lua`, see the approved-command test fail, and restore it. Not a test: it shows the new test can fail.

### Code review

`lua/quickfix-review/cli.lua` lists approved in its usage.
```sh
grep -cF "'  approved" lua/quickfix-review/cli.lua
```
→ prints `1`

`lua/quickfix-review/cli.lua` writes to stdout in one place only.
```sh
grep -c "io.stdout:write" lua/quickfix-review/cli.lua
```
→ prints `1`

`doc/tags` has the :ReviewApprove help tag.
```sh
grep -cF ":ReviewApprove" doc/tags
```
→ prints `1`

- Every view and command decides "approved" through `store.is_approved`; none inspects turns itself.

## Other steps

- [ ] (commit 2) Docs: `README.md` and `doc/quickfix-review.txt` document `:ReviewApprove`, the `approve` keymap and the turn lines, and the help's description of the records `comments()` returns [E11] says a new answer is a turn in `replies`, not `response`; `docs/journal.md` gains the `reply` event and the `replies` record field, which it lacks [E8]. Regenerate `doc/tags`.
- [ ] (commit 3) Docs: `README.md` and a new `qfr.lua` section in `doc/quickfix-review.txt` document the `approved` command, export's `replies` and `approved` fields, that `respond` adds a turn (the README says it replaces [E10]), and the agent workflow: answer with `respond`, fix what `approved` lists, then `respond <id> 'Done: <what changed>'`, which ends the approval. Regenerate `doc/tags`.

## Do not

- Do not let anything but the JSON array reach stdout from `approved`: messages go to stderr, or a caller cannot parse it.
- Do not trust `vim.json.encode` to print an empty `replies` as `[]`. `export` guards its empty list because an empty table has encoded as `{}` [E2], though Neovim 0.12.6 prints `[]` [E12].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/cli.lua` `export`:
1. syncs the review, and on failure writes a message to stderr and returns 1;
2. builds one table per `store.all()` comment with `id`, `filename`, `kind`, `body`, `response`, and `lnum` and `end_lnum` from `store.range`;
3. writes `[]` when there are none, else the list's JSON, then a newline.

**E2.** `lua/quickfix-review/cli.lua` `export` writes the literal `[]` under a comment saying `vim.json.encode({})` is `'{}'`.

### Lists

**E3.** `lua/quickfix-review/export.lua` marks an outdated comment with a suffix on its line reference.
```sh
grep -cF "line_ref = line_ref .. ' (outdated)'" lua/quickfix-review/export.lua
```
→ prints `1`

**E4.** `lua/quickfix-review/store/view.lua` prefixes an outdated quickfix row with [outdated].
```sh
grep -cF "text = '[outdated] ' .. text" lua/quickfix-review/store/view.lua
```
→ prints `1`

**E5.** `lua/quickfix-review/history.lua` fills a row's changes only for update events.
```sh
grep -cF "changes = ev.op == 'update' and changes(ev) or ''," lua/quickfix-review/history.lua
```
→ prints `1`

**E6.** `lua/quickfix-review/cli.lua` dispatches exactly three commands.
```sh
grep -oE "cmd == '[a-z]+'" lua/quickfix-review/cli.lua
```
```expect
cmd == 'export'
cmd == 'clear'
cmd == 'respond'
```

**E7.** `doc/quickfix-review.txt` does not mention qfr.lua.
```sh
grep -c "qfr.lua" doc/quickfix-review.txt
```
→ prints `0`

**E8.** `docs/journal.md` does not mention replies.
```sh
grep -c "reply" docs/journal.md
```
→ prints `0`

**E9.** `test/test_cli.lua` tests that an empty export prints [].
```sh
grep -cF "export of an empty project prints []" test/test_cli.lua
```
→ prints `1`

**E10.** `README.md` says respond replaces the earlier response.
```sh
grep -cF "sets the comment's response, replacing any earlier one" README.md
```
→ prints `1`

**E11.** `doc/quickfix-review.txt` describes a comment record with a response field.
```sh
grep -cF '{ id, filename, kind, body, response,' doc/quickfix-review.txt
```
→ prints `1`

### Outside

**E12.** Neovim 0.12.6 encodes an empty Lua table as a JSON array, nested or not.
```sh scratch-repo
nvim --clean --headless -l /dev/stdin <<< 'io.stdout:write(vim.json.encode({ a = {} }))'
```
→ prints `{"a":[]}`
