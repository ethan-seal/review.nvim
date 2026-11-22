---
# quickfix-review-nvim-jdu0
title: Export comments that have no file or line
status: draft
type: task
priority: normal
created_at: 2026-11-20T18:33:48Z
updated_at: 2026-11-21T14:35:52Z
---

## Review

**Symptom**: a comment with no file or line is left out of `qfr.lua export` and `:ReviewExport`.

**Decision: Export comments that have no file or line, without a location.**
- A filter that drops data: the export lists only comments the quickfix list can show [E3][E4].
- Neovim never writes one: an add without a location is refused, and a move writes only a valid line [E1]. One comes from a journal line written by hand, by a tool or by an older version. The review keeps it: loading doesn't drop it, and it still counts in `:ReviewClear` [E2].
- Nothing else changes: still no quickfix entry, sign or jump [E3], and `qfr.lua respond`, `approve` and edits still refuse it [E5].

| Situation | What you'll see |
|---|---|
| `qfr.lua export` or `qfr.lua approved` with such a comment | Its row, with `"lnum":null,"end_lnum":null`, and `"filename":null` when it has none |
| `:ReviewExport` with such a comment | Its item, with `(no location)` where the `file:line` goes |

**Breaks or can't be undone:** a tool that assumes `qfr.lua export` always sets `filename` and `lnum` now meets `null`.

**Not in this bean:** showing, replying to, approving or editing such comments, in Neovim or with `qfr.lua`: not planned.

**My choices, unconfirmed:**
- JSON keys present as `null`, not left out; a comment with a file but no valid line keeps its `filename`.
- The markdown reads `(no location)`.
- Both exports list them after the placed ones, each group in journal order (a restored comment moves to the end).
- A journal line with no kind or body exports as kind `note` and an empty body, as others do.

**Terms:** **Unplaced comment**: a live comment with no file or no valid line. Code: `store.unplaced`.

**Background.** `record.normalize` returns nil for an unplaced record, so `view.view_of` drops it and `store.all()`, which both exports read, never lists it [E3][E4].

## The edit

### Commit 1: Export comments that have no file or line

An unplaced comment is exported as its record normalized like any other, with `lnum` and `end_lnum` nil and `filename` nil unless the record has a non-empty one; `record` gains that normalizing, and `normalize` stays as is [E3].

- `store.unplaced()` reads `journal.comments()`, after the same sync as `store.all()`, and returns those `view_of` drops, in journal order: `view.comments()` no longer holds them [E3]. Callers: `cli.lua` `print_comments` and `init.lua` `export_review`, each appending them after `store.all()`.
- `cli.lua` `comment_row` writes `vim.NIL` for the missing fields; `export.to_markdown` writes `(no location)` as the line reference and no snippet. Neither calls `store.range`, `store.is_outdated` or `fnamemodify` on an unplaced comment [E4][E6].
- The view, quickfix list and every other `store.all()` caller stay untouched.
- `README.md` and `doc/quickfix-review.txt` export sections: one sentence on such comments.

## Verify

### Tests

```sh
scripts/test.sh test/test_cli.lua test/test_persistence.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) A journal with a placed comment and a hand-written add event with no filename → `qfr.lua export` prints both rows, the second with `filename`, `lnum`, `end_lnum` null; the quickfix list holds one entry.
- [ ] (commit 1) The same journal → `:ReviewExport` markdown has two items, the second with `(no location)`, no snippet and no `v:null` path.
- [ ] (commit 1) An add event with a filename and no line → exported with that `filename` and null lines; one with neither kind nor body → kind `note`, an empty body.

### Manual

- Negative check: make `store.unplaced()` return nothing; the first test fails.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store.lua` `M.add` logs nothing when `record.normalize` returns nil; `M.update` logs a location only from a parsed anchor, which needs a valid line, and positions are never logged.

**E2.** `lua/quickfix-review/reduce.lua` `valid` accepts any record with a non-empty string id, and `add`, `restore` and `clear` check nothing more; `journal.comments()` returns the reduced list unfiltered, and `store.clear` logs all of it.

**E3.** `lua/quickfix-review/store/record.lua` `normalize` returns nil, before filling any field, when `filename` is not a non-empty string or `lnum` is not a valid line; `lua/quickfix-review/store/view.lua` `view_of` keeps no comment for such a record; `sync` keeps only the comments `view_of` returns, as `view.comments()`, which `store.all()` returns and the quickfix list, signs and jumps read.

**E4.** `lua/quickfix-review/cli.lua` `print_comments` builds its rows from `store.all()` through `comment_row`, which calls `store.range`; `lua/quickfix-review/init.lua` `export_review` passes `store.all()` to `export.to_markdown`, which calls `fnamemodify`, `store.range` and `store.is_outdated` on each item before its line reference.

**E5.** `lua/quickfix-review/store.lua` `append_turn` (respond, approve) and `edit` return `'missing'` for a record `view_of` drops.

### Outside

**E6.** Neovim 0.12.6, 2026-11-20: `vim.fn.fnamemodify(nil, ':p')` run in `/tmp` returns `/tmp/v:null`, not an error.
