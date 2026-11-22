---
# quickfix-review-nvim-9h0e
title: Compare full comment records in the generated journal tests
status: completed
type: feature
priority: normal
created_at: 2026-11-19T21:11:20Z
updated_at: 2026-11-22T16:04:07Z
parent: quickfix-review-nvim-lmmg
---

## Review

**Decision: The random review-history tests compare every field of each comment and use all six default comment types.**
- A missing-field blind spot: the tests check a comment read back from the review files against only the same list of seven comment fields, so a new field that is lost or changed passes [E2] [E9].
- A comment read back that differs from the expected one in any field now fails the test. The random runs of comment adds and edits now use `praise` and `insight` too [E10] [E3].
- The tests name and start review files exactly as the plugin does, and write every field a comment holds. Tests only: nothing a user sees changes.

| Situation | What you'll see |
|---|---|
| A comment read back differs from the expected one in any field | `<name>: failed on seed <n> (QFR_SEED=<n> replays it)`, the steps, then both comment lists with every field |
| Today's plugin | every generated test passes |

**Rests on tests not yet written:** commit 3 changes every history's bytes (torn splits, rewritten positions); the suite after it is their first run.

**Breaks or can't be undone:** nothing.

**Not in this bean:** simulated files and writers (quickfix-review-nvim-xqhy, quickfix-review-nvim-wpiv, quickfix-review-nvim-y4uh); moving these properties onto the simulator (quickfix-review-nvim-4dx6, blocked by this bean).

**My choices, unconfirmed:** generated lines write each object's keys in sorted order.

**Background.** test/gen_journal.lua generates journal histories and an oracle; the reader and sealing properties in test/test_reader.lua and test/test_sealing.lua compare what a sync holds in memory with the oracle, through each file's `shape` [E2]. The encoder keeps its own seven-field list [E1]. A check on 2026-11-18 found all 47 reader and sealing tests pass with `shape` printing whole records on today's generator; the plugin keeps every logged field of a record [E7], and the oracle folds updates as the plugin does [E6].

## The edit

### Commit 1: Compare full comment records in the reader and sealing properties

`shape` in test/test_reader.lua and test/test_sealing.lua becomes the printed list of whole records (vim.inspect, which sorts keys [E12]); their `COMMENT_KEYS` goes. Both sides of each comparison still go through `shape` [E2].

### Commit 2: Name generated segment files with segment.name

test/gen_journal.lua drops `seg_name` and `seg_path` for `segment.name` and `segment.path` (store/segment.lua) [E4]. No byte changes.

### Commit 3: Write every comment field and draw comment types from config

The generator's line encoder writes every key a table holds, keys sorted at every level, arrays as JSON arrays; `COMMENT_KEYS` goes from test/gen_journal.lua. Comments, an update's `set` and the header all go through it.

- `COMMENT_KINDS` is `config.type_order(config.default_comment_types)` [E3].
- Header lines encode `log.segment_header(journal_id, n)` [E4]; every header read decodes JSON, so sorted keys read the same [E8]. The header bytes the readers accept stay pinned by the literal `HEADER` in test/test_log.lua [E5] [E11], so no new fixed test.
- Byte writes stay io.open and uv.fs_rename; the oracle stays its own decoder and fold [E6].

## Verify

### Tests

```sh
scripts/test.sh test/test_gen_journal.lua test/test_reader.lua test/test_sealing.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) reader and sealing properties: every comment in memory compared whole against the oracle's → pass on today's generator.
- [ ] (commit 2) test_gen_journal "the same seed gives the same history" and "the oracle reads what was written" pass unchanged.
- [ ] (commit 3) test_gen_journal "every default comment type is drawn": over seeds 1..gen.SEEDS each name in `config.type_order(config.default_comment_types)` is an add's kind.

### Manual

- Negative check: temporarily make `journal.comments()` return each record with an extra key `x = 1`; the races property in test/test_reader.lua fails on seed 1 at its per-sync check, printing both lists. Revert. A test cannot break the plugin's own records and stay in the suite.

### Code review

`test/gen_journal.lua` requires only the log, segment and config modules of the plugin.
```sh
grep -o "require('quickfix-review[a-z.-]*')" test/gen_journal.lua
```
```expect
require('quickfix-review.log')
require('quickfix-review.store.segment')
require('quickfix-review.config')
```

## Do not

- Encode a whole object with one `vim.json.encode` call: its key order follows table iteration [E13], so a seed's bytes can differ between runs.
- Replace the literal `HEADER` in test/test_log.lua with `log.segment_header`: it and `seed_journal`'s in test/init.lua are the only compact literal v3 headers in the tests, and only `HEADER` is read through every header reader the plugin calls, the one check that today's header bytes still read [E5] [E11].
- Send the oracle's decoding or folding through log, reduce or test_helper.

---

## Evidence

### Code

**E1.** `test/gen_journal.lua` comment_obj writes only the keys in its COMMENT_KEYS that a table holds, in that list's order; it encodes both an add's comment and an update's set.

**E2.** `test/test_reader.lua` and `test/test_sealing.lua` shape copies only the COMMENT_KEYS fields of each record before vim.inspect; in_memory and every oracle comparison go through it.

**E3.** `lua/quickfix-review/config.lua` type_order(default_comment_types) gives all six default names, in default_type_order.

**E4.** `lua/quickfix-review/log.lua` segment_header returns { op = 'header', v = VERSION, journal_id, seg }; `lua/quickfix-review/store/segment.lua` name is string.format('%06d.jsonl', n), path joins dir and name; `test/gen_journal.lua` header_line, seg_name and seg_path build the same.

**E5.** `test/test_log.lua` HEADER is a literal v3 header, written alone or before events and read through log.read, log.parse, log.read_header and file.read.

**E6.** `test/gen_journal.lua` oracle decodes each line of a headed segment with vim.json.decode and `log.parse`'s `luanil` options, deep-copies each id's first add, and folds an update as `lua/quickfix-review/reduce.lua` does: set then unset, never id. The generator writes only add, update and delete.

**E7.** `lua/quickfix-review/store/reader.lua` passes each line to `log.parse`, `lua/quickfix-review/store/journal.lua` each event to `reduce.apply`; `lua/quickfix-review/reduce.lua` add stores the logged record itself, update replaces it with a copy, set then unset applied; `journal.comments` returns them unchanged.

**E8.** `lua/quickfix-review/log.lua` parse, header_of and read_header decode a line as JSON and take a header by op and journal_id, not bytes; so do the test-side header reads (oracle, `test/test_gen_journal.lua`, `test/init.lua`).

### Lists

**E9.** The seven-field list appears in exactly these test files.
```sh
grep -rlF "{ 'id', 'filename', 'kind', 'body', 'response', 'lnum', 'end_lnum' }" test
```
```expect
test/gen_journal.lua
test/test_reader.lua
test/test_sealing.lua
```

**E10.** `test/gen_journal.lua` draws four comment types, without praise or insight.
```sh
grep -F "local COMMENT_KINDS" test/gen_journal.lua
```
→ prints `local COMMENT_KINDS = { 'issue', 'suggestion', 'note', 'question' }`

**E11.** Exactly two test files hold a compact literal v3 header.
```sh
grep -rlF '"op":"header","v":3' test
```
```expect
test/init.lua
test/test_log.lua
```

### Outside

**E12.** Neovim 0.12.6: `vim.inspect` sorts table keys (runtime/lua/vim/inspect.lua, sortKeys; checked 2026-11-19).

**E13.** Neovim 0.12.6: `vim.json.encode` writes an object's keys in table iteration order (two header tables built in different orders encoded differently; checked 2026-11-19).
