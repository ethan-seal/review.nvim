---
# quickfix-review-nvim-d6e3
title: Highlight backtick code spans in the :ReviewView float and :ReviewList preview
status: draft
type: feature
created_at: 2026-11-23T00:46:27Z
updated_at: 2026-11-23T00:46:27Z
---

## Review

**Decision: color text inside backticks in the :ReviewView float and the :ReviewList thread preview.**
- Nothing else changes: the text, wrapping, search highlights and the code section of the preview stay as today.

| Situation | What you'll see |
|---|---|
| A body or reply holds `` `name` `` or ``` ``a`b`` ``` | The whole code text, backticks included, in `QuickfixReviewCode` (linked to `String` unless you define it), in both views |
| Code text that wraps onto the next row | Each piece is colored on its own row |
| A backtick with no matching closing backtick (the same number of them, so ` `` ` closes only at ` `` `) | Shown plain |
| A word you typed in :ReviewList's prompt falls inside code text | That word's search highlight shows over the code color |

**Breaks or can't be undone:** nothing.

**Not in this bean:** picker result rows, the markdown export and the location list stay plain (not planned); other markdown (bold, links, fenced blocks) is not highlighted (not planned).

**My choices, unconfirmed:** the group name `QuickfixReviewCode`; its default link `String`; backticks stay visible, not concealed; a span never crosses a newline in the text; a run of N backticks closes only at the next run of exactly N (CommonMark's rule); a backtick in a comment's type label is treated like any other.

**Background**: `edit.view_comment` builds the float's lines from `edit.thread_lines` and draws no highlights [E1]. `edit.thread_lines` splits each text on newlines and wraps each piece with `wrap_line`, which returns bare strings and drops a continuation row's extra leading spaces [E2]. `picker_preview.thread_part` puts a header above the same `thread_lines` rows, and `show` draws whole-line groups and `TelescopeMatching` marks at the default priority [E3]. The whole headline and each turn line are scanned; the `[KIND]` label comes from stored data, so a backtick in a kind can open a span there, which is accepted [E5]. Plugin groups are default links set in `utils.init_highlights`, re-run on `ColorScheme` [E4].

## The edit

### Commit 1: Draw row spans through one helper and report wrap_line row starts

A behaviour-preserving refactor. `utils.highlight_spans(bufnr, ns, spans, group, priority)` draws `{ row, start, finish }` spans (0-based row, 1-based inclusive bytes) as `hl_group` extmarks; `picker_preview.show`'s `TelescopeMatching` loop becomes a call to it with no priority, so those marks keep the default 4096 [E3]. `wrap_line` also reports each row's start byte in its input; its callers (`thread_lines` and `view_comment`'s `OUTDATED_NOTE` wrap) keep only the strings, so nothing on screen changes [E2].

### Commit 2: Color backtick code spans in the :ReviewView float

`edit.thread_lines` becomes the source of a thread's code spans: it returns its lines and the spans, in the `highlight_spans` format.

- Spans are found on each newline-separated text line before wrapping, then mapped onto the wrapped rows through `wrap_line`'s row starts, so a span cut by a wrap yields one entry per row [E2].
- `edit.view_comment` keeps only the lines when extending its list (a bare `list_extend` would take the spans as its `start`), offsets each thread's spans by the rows above it (separators and wrapped note rows), and draws them with `utils.highlight_spans(..., utils.CODE_HL, <priority below 4096>)` in a new namespace of its own [E1].
- `utils.CODE_HL = 'QuickfixReviewCode'`, defined in `utils.init_highlights` as `{ link = 'String', default = true }` [E4].

### Commit 3: Color backtick code spans in the :ReviewList preview

`picker_preview.thread_part` returns the spans from `thread_lines`, offset by its header rows, as a new last value; `show` takes it as a matching last parameter, so all three calls (`thread_view` and both `thread_and_code_view` paths, including "Cannot read") draw it [E3]. `show` draws the spans after clearing its namespace, through `utils.highlight_spans` with the same priority as commit 2, below the `TelescopeMatching` marks. Only thread rows get spans; the code section under the divider is untouched. Extend `Picker:preview` in `test/init.lua` to also return the `QuickfixReviewCode` marks, in its own 0-based, end-exclusive form [E6].

## Verify

### Tests

`scripts/test.sh test/test_comments.lua test/test_picker.lua` → exit 0 (after commit 1, with the tests unchanged)
`scripts/test.sh` → exit 0

- [ ] (commit 2) the float colors code spans: body ``Use `foo` and ``a`b`` here``, reply ``fixed `bar` `` → highlighted texts are exactly `` `foo` ``, ``` ``a`b`` ```, `` `bar` ``, each in `QuickfixReviewCode`
- [ ] (commit 2) a span cut by wrapping at width 80 is colored on both rows and nothing else on them is; ``a ` b`` and ``` ``x` ``` color nothing
- [ ] (commit 2) `QuickfixReviewCode` links to `String`; a user's own definition survives `:doautocmd ColorScheme`
- [ ] (commit 3) both thread previews color the spans in the thread rows, not in the path row or the code section; with prompt `foo` the `TelescopeMatching` mark on `foo` is drawn above the code color

### Manual

- Add a comment with `` `x` `` and a long span that wraps, open `:ReviewView` and `:ReviewList` under your colorscheme: spans read as code and the prompt marks stay visible. Judging the look needs eyes.
- Negative check: make the closer accept any backtick run; the ``` ``a`b`` ``` test fails.

## Other steps

- [ ] (commit 3) Document `QuickfixReviewCode` beside `QuickfixReviewApproved` in `README.md` and `doc/quickfix-review.txt`, and mention the coloring in the `:ReviewView` and `:ReviewList` text.

## Do not

- Do not link the group to `@markup.raw`: the default colorscheme leaves it undefined, so spans would show plain [E7].
- Do not find spans on wrapped rows: a span cut by a wrap is then missed or mismatched [E2].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/edit.lua` `view_comment` builds the float's lines in this order: for each comment on the line, a blank line before every comment after the first, the wrapped `OUTDATED_NOTE` when outdated outside a diff buffer, then `vim.list_extend(wrapped, M.thread_lines(c, width))`; it sets them in a scratch buffer and opens the float with no extmarks; `edit.lua` has no highlight namespace.

**E2.** `lua/quickfix-review/edit.lua` `thread_lines` splits the headline and each turn's text on `\n` and wraps each piece with `wrap_line`, which returns only strings, leaves the breaking space at the end of the earlier row, and strips further leading whitespace from the next row (`gsub('^%s+', '')`).

**E3.** `lua/quickfix-review/picker_preview.lua` `thread_part` returns the location row, an optional unwrapped `OUTDATED_NOTE` row and a blank row, then the `edit.thread_lines` rows, plus prompt marks as `{ row, start, finish }` (0-based row, 1-based inclusive bytes); `show` clears its namespace, then draws `line_hl_group` rows and `TelescopeMatching` extmarks with no `priority` (Neovim's default 4096); it is called from `thread_view` (as `show(bufnr, thread_part(...))`) and from `thread_and_code_view` on its normal and "Cannot read" paths.

**E4.** `lua/quickfix-review/utils.lua` `init_highlights` sets `QuickfixReviewOutdated` and `QuickfixReviewApproved` as `default = true` links; `lua/quickfix-review/init.lua` calls it again on `ColorScheme`.

**E5.** `lua/quickfix-review/store/record.lua` `headline` returns `[KIND] body` (or `[KIND:L1-5] body`) with the label `c.kind:upper()`, where `kind` is taken from stored or imported data and only lowercased; `turn_line` returns `<who>: <text>`, `<who>: approved[: <text>]` or `<who>: approval withdrawn[: <text>]`, with `<who>` the fixed `Agent` or `You`.

**E6.** `test/init.lua` `Picker:preview` returns the preview lines and only the extmarks whose `hl_group` is `TelescopeMatching`, as `{ row, start_col, end_col }` (0-based, end exclusive).

### Outside

**E7.** Under `nvim --clean` (v0.12.6), `nvim_get_hl(0, { name = '@markup.raw' })` returns an empty table while `String` has a foreground; observed 2026-11-22.
