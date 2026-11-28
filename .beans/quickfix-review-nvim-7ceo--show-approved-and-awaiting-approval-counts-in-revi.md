---
# quickfix-review-nvim-7ceo
title: Show approved and awaiting-approval counts in :ReviewSummary
status: draft
type: feature
created_at: 2026-11-23T01:06:19Z
updated_at: 2026-11-23T01:06:19Z
---

## Review

**Decision: `:ReviewSummary` adds a second line counting approved comments out of approved plus awaiting approval.**
- A comment is awaiting approval when the agent's answer is its last turn and that answer asks for a decision: its last paragraph has `Recommendation:`, or it ends with a question containing `approve this` or `should I` (any case; `should I` as whole words).
- `summary_data()` gains the two counts, so Lua callers get them too.
- The README and help tell agents to end an answer that needs approval this way.
- The `:ReviewApprove` picker keeps its own `awaiting approval` label for any agent answer that comes last [E3]; nothing else changes.

| Situation | What you'll see |
|---|---|
| one approved comment, two whose last turn is an agent answer ending `Recommendation: rename it` or `Should I rename it?` | `Review: 3 total (…)` then `Approved: 1/3 (2 awaiting approval)` |
| the agent's last answer asks nothing (`Done: renamed it`), or your turn is last (a reply, a withdrawn approval), or no answer yet | the comment counts in neither number; with only such comments, `Approved: 0/0 (0 awaiting approval)` |

**Breaks or can't be undone:** nothing. `summary_data()` keeps `total` and `by_type` and adds a field.

**Not in this bean:** changing the `:ReviewApprove` picker labels (not planned); `qfr.lua` output (not planned).

**My choices, unconfirmed:** the field `approval = { approved = n, awaiting = n }`; an approved comment counts whatever its answer says; a question's sentence starts after the last `.`, `!`, `?` or blank line before the final `?`; two lines bring up Neovim's press-ENTER prompt when `cmdheight` is 1.

**Background.** `summary_data()` and `summary()` in `lua/quickfix-review/init.lua` count comments by type and print one line [E1]. Approval is read from a comment's turns by `record.is_approved` in `lua/quickfix-review/store/record.lua`, re-exported from `store` [E2] [E4].

## The edit

### Commit 1: Count approved and awaiting-approval comments in :ReviewSummary

A new predicate, `record.awaits_approval(c)`, says whether a comment's last turn is an agent answer that asks for a decision. It sits beside `is_approved` and reads turns only through `M.turns` [E2]; `store` re-exports it as it does `is_approved` [E4].

- True only when the last turn's author is `agent`; false for an approved comment, so the two counts never overlap.
- The text is lowercased and trailing whitespace dropped before matching. The last paragraph is the text after the last line holding only whitespace.
- `should i` matches only between word frontiers (`%f[%w]should i%f[%W]`), so `should it` does not.

`summary_data()` adds `approval = { approved = n, awaiting = n }` over the same `store.all()` list [E1]. `summary()` prints its line as today, then `Approved: <approved>/<approved + awaiting> (<awaiting> awaiting approval)`. `No review comments` is unchanged.

## Verify

### Tests

```sh
scripts/test.sh test/test_comments.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

Tests in `test/test_comments.lua`, after `capture_print`, building turns with `store.respond` and `store.set_approve` [E5]:

- [ ] (commit 1) awaits_approval: last paragraph `recommendation: X` after a blank line → true; `Recommendation:` only in an earlier paragraph → false; `Approve this?` and `OK, should I rename it?  ` → true; `Should it stay?` → false; `Should I? Done.` → false; a matching answer followed by your reply or an approve → false
- [ ] (commit 1) summary_data and `:ReviewSummary` with one approved, two awaiting, one `Done: renamed it`, one with no answer: `approval` is `{ approved = 1, awaiting = 2 }`, the second printed line is `Approved: 1/3 (2 awaiting approval)`
- [ ] (commit 1) `:ReviewSummary` with comments but no answers: second line `Approved: 0/0 (0 awaiting approval)`

### Manual

- Break the frontier check (match plain `should i`); the `Should it stay?` assertion fails. Restore.

## Other steps

- [ ] (commit 1) Document: `:ReviewSummary` in the README command table and the help; `approval` under `*quickfix-review.summary_data()*`; in step 1 of the agent workflow (README and `*quickfix-review-qfr-workflow*`), end an answer that needs approval with a `Recommendation: …` paragraph or an `Approve this?` / `Should I …?` question [E6].

## Do not

- Do not reuse `approval_state` from `edit.lua` for the count; it labels every last agent answer `awaiting approval` [E3].
- Do not match `should i` without frontiers: `should it` and `should include` would count.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/init.lua` `M.summary_data` counts `store.all()` by `item.kind` into `{ total, by_type }` over `utils.get_comment_types()`; `M.summary` prints `No review comments` for zero, else `Review: %d total (<n type>, …)`.

**E2.** `lua/quickfix-review/store/record.lua` `M.turns(c)` returns the turns oldest first, each with `author`, `kind`, `text`, starting with an old record's `response` as an agent reply; `M.is_approved(c)` is true when the last turn is a user `approve`.

**E3.** `lua/quickfix-review/edit.lua` `approval_state` returns `approved`, else `awaiting approval` when the last turn's author is `agent`, else `no reply`; only `M.approve` uses it, for the picker row label and the toggle direction.

**E4.** `lua/quickfix-review/store.lua` `M.is_approved` and `M.turns` forward to `record`.

**E5.** `test/test_picker.lua` checks `store.respond(id, text)` returns `'responded'` and `store.set_approve(id, true)` returns `'replied'`. `test/test_comments.lua` defines `capture_print(fn)` after the `summary_data` test, and returns the printed lines.

**E6.** `doc/quickfix-review.txt` has `*:ReviewSummary*` ("Show a summary of comment counts by type."), `*quickfix-review.summary_data()*` and `*quickfix-review-qfr-workflow*` with step 1 `answers each comment with respond <id> '<what it proposes>'`; `README.md` has the same step and the `:ReviewSummary` table row.
