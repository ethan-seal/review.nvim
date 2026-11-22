---
# quickfix-review-nvim-gfa0
title: Type-check the plugin with lua-language-server, starting with the comment record and its positions
status: draft
type: task
created_at: 2026-11-19T20:44:04Z
updated_at: 2026-11-19T20:44:04Z
---

## Review

**Decision: type-check the plugin with lua-language-server, with type notes for what a saved comment holds, its saved range and current range.**
- type checking by lua-language-server, from type notes written as `---@` comments; the code stays Lua
- `scripts/typecheck.sh` fails on any type warning in `lua/`, `plugin/` and `scripts/`; `scripts/test.sh` runs it after every suite run, full or targeted, and prints its warnings; they never stop or fail the tests
- today's 30 warnings [E12] are cleared with type notes, or a comment that turns off one warning and says why; no behaviour changes

| Situation | What you'll see |
|---|---|
| `scripts/typecheck.sh` on a clean tree | exit 0, `Diagnosis completed, no problems found` |
| a change uses a comment loaded from disk without checking that it loaded | exit 1, `lua/<file>:<line>:<col> [Warning] Need check nil. (need-check-nil)` |
| `scripts/test.sh`, with or without test files, while a type warning exists | suite, then the warnings; exit status is the suite's |
| `lua-language-server` not on `PATH` | exit 1, `typecheck: lua-language-server not found (try: nix shell nixpkgs#lua-language-server)` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** types for each saved change to a review, not filed yet; other modules and `test/` (300 warnings [E12]), not planned; a Teal port, not planned.

**My choices, unconfirmed:** `test/` is left out; a warning reported by `scripts/test.sh` does not change its exit status; any Warning fails `scripts/typecheck.sh`; the missing-tool message.

**Terms:**
- **saved range**: the lines a comment's anchor pins it to, numbered in its snapshot's version of the file; rewritten on a save or `:ReviewReanchor` [E2][E4]. Code: `anchor.lnum`/`end_lnum`
- **current range**: where the comment is shown now, worked out from the saved range and the file as it is; a best guess when outdated [E3]. Code: a pos's `lnum`/`end_lnum`

**Background**: `store/record.lua` `normalize` builds a comment from a stored record, or nil [E1]. Nothing in `lua/` is annotated [E9] and there is no LuaLS config [E10].

## The edit

### Commit 1: Type-check the plugin with lua-language-server

A check that runs LuaLS against Neovim's type definitions and fails on any warning.

- `.luarc.json` at the repo root, exactly:

```json
{
  "runtime.version": "LuaJIT",
  "workspace.library": ["$VIMRUNTIME/lua", "${3rd}/luv/library"],
  "workspace.checkThirdParty": false,
  "workspace.ignoreDir": ["test"]
}
```

- `scripts/typecheck.sh`, no arguments: first, the missing-tool message if `lua-language-server` is not on `PATH`; then from the repo root, `VIMRUNTIME` taken from the `nvim` on `PATH` (never an inherited one), and `lua-language-server --check=. --checklevel=Warning --check_format=pretty --logpath=<temp dir>`, exiting with its status [E13][E14].
- Clear the 30 warnings [E12] with comment lines only: `---@param`/`---@return`/`---@type` on the source function first, then `---@cast`; `---@diagnostic disable-next-line: <code> -- <reason>` only for deliberate code (the `vim.notify` override, the Neovim 0.10 fallbacks [E8][E11]). A real bug: suppress it, naming a new bean in the reason.
- `scripts/test.sh`: after the suite, with or without test files, run `scripts/typecheck.sh` and print its output; exit with the suite's status, whatever the check returns.

### Commit 2: Type the comment, its saved range and its current range

LuaLS classes for the comment `normalize` returns, its anchor (the saved range) and its pos (current range and state).

- In `record.lua`, classes for:
  - the comment [E1]: `kind` and `body` never nil; `anchor` optional (`view_of` fills it [E6]); an optional `pos`, which `init.comments` adds [E7];
  - the anchor [E2]: `lnum`/`end_lnum` required, `sha`, `lines`, `before`, `after` optional;
  - a reply turn [E1], `text` optional.
- `normalize` and `parse_anchor` return `<class>|nil`.
- In `track.lua`: a pos class with `sha` optional and `state` `'current'|'shifted'|'outdated'` [E3]; `pos` and `relocate` return one, never nil; `positions` a map from comment id to one.
- `record.pos` returns a pos or nil; `record.range` two integers (current range, else saved range, else the comment's own lines); `record.headline` a string [E5].
- Each `lnum`/`end_lnum` doc names its range: the anchor's saved, a pos's current, the comment's own the stored lines, read only without an anchor (written equal to the saved range [E4]).

## Verify

### Tests

- `scripts/typecheck.sh` → exit 0
- `scripts/test.sh` → exit 0, ending with the type check's `no problems found`

### Manual

- [ ] (commit 2) Negative check: in `lua/quickfix-review/store/record.lua`, add `local x = M.normalize({}).id` → `scripts/typecheck.sh` exits 1 with `need-check-nil` at that line; add `local p = track.pos(c); p.state = 'moved'` → exit 1 with a type mismatch; with both in, `scripts/test.sh test/test_config.lua` runs the tests, prints both warnings after them and exits 0. Revert both.
- [ ] (commit 1) Run `scripts/typecheck.sh` with a `PATH` holding only `nvim`'s directory, bash invoked by absolute path → the missing-tool message, exit 1.
- [ ] (commit 2) (you) In Neovim with `lua_ls`, hover a `record.normalize(...)` result in `store.lua` → shows the comment class or nil, each line field's doc naming saved range or current range.

### Code review

Each commit's change under `lua/` is comment lines only, no code line touched:

```sh
git show --format= <commit> -- lua | grep -E '^[+-]' | grep -vE '^(\+\+\+|---|[+-]\s*--|[+-]\s*$)'
```
→ 0 lines

- Every `---@diagnostic disable` carries a reason, and none covers a whole file.
- The classes' fields and optionality match what `normalize`, `parse_anchor`, `parse_replies` and `make_pos` build.

## Other steps

- [ ] (commit 1) `test/README.md`: one paragraph on `scripts/typecheck.sh`, that every `scripts/test.sh` run reports its warnings without failing, and `nix shell nixpkgs#lua-language-server` for a machine without it.

## Do not

- Do not silence a warning by changing code (an `assert`, a default, dropping a fallback): Neovim 0.10 is still supported [E11], and commit 1 must not change behaviour.
- Do not add `"diagnostics.globals": ["vim"]`, and do not hard-code the Nix store runtime path: with the runtime library missing, `vim` would check as an untyped global instead of failing loudly [E13].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/record.lua` `normalize`:
1. nil without a non-empty `filename` or a whole `lnum` ≥ 1;
2. else `id`, `filename`, `kind`, `body`, `lnum`, `end_lnum`, `created_at`, and the possibly-nil `response`, `replies` (turns `{ eid, ts, author, kind, text }`, `text` optional on an approve), `context`, `anchor`, `extra`.

**E2.** `lua/quickfix-review/store/record.lua` `parse_anchor` returns `{ sha, lnum, end_lnum, lines, before, after }`, all but the line numbers possibly nil; nil without a valid `lnum`.

**E3.** `lua/quickfix-review/track.lua`:
1. `make_pos` builds a pos `{ sha, lnum, end_lnum, state }`, `state` `current`, `shifted` or `outdated`, `sha` possibly nil;
2. `relocate` and `pos` always return one; `positions` returns `{ [id] = pos }`;
3. an `outdated` pos's lines are a guess, possibly clamped to the file.

**E4.** `lua/quickfix-review/edit.lua` on add, and `lua/quickfix-review/store.lua` on re-anchor (a save, `:ReviewReanchor`), write `lnum`/`end_lnum` and the anchor from the same lines.

**E5.** `lua/quickfix-review/store/record.lua`: `pos` is nil without an id, filename or anchor; `range` returns two numbers (pos, else anchor, else own lines); `headline(c, lnum?, end_lnum?)` a string.

**E6.** `lua/quickfix-review/store/view.lua` `view_of` fills a missing `anchor` from the record's lines.

**E7.** `lua/quickfix-review/init.lua` `comments` adds a `pos` field to each copy.

**E8.** `lua/quickfix-review/cli.lua` replaces `vim.notify`; `track.lua` and `store/maintenance.lua` keep 0.10 fallbacks.

### Lists

**E9.** `lua/`, `plugin/`, `scripts/` have no annotation.
```sh
grep -rn -- '---@' lua plugin scripts
```
→ 0 lines

**E10.** The repo has no LuaLS config.
```sh
ls -A | grep -c luarc
```
→ prints `0`

**E11.** `README.md` supports 0.10.
```sh
grep -c "Requires Neovim 0.10 or later" README.md
```
→ prints `1`

### Outside

**E12.** Baseline, 2026-11-19 at `9dfd10a`, LuaLS 3.19.2, config above:

| Tree | Warnings |
|---|---|
| `lua/` | 30 in 12 files |
| `plugin/`, `scripts/` | 0 |
| `test/` | 300 |

Expected: 0 after each commit.

**E13.** LuaLS 3.19.2 expands `$VIMRUNTIME` in `workspace.library`; unset, the check gives 670 problems (2026-11-19).

**E14.** LuaLS 3.19.2 `--check` exits 1 on any problem, else 0; `pretty` format prints `<file>:<line>:<col> [Warning] <message> (<code>)` (2026-11-19).

