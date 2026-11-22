---
# quickfix-review-nvim-wjw4
title: Keep a comment's Git context when Neovim quits right after the add
status: completed
type: bug
priority: normal
created_at: 2026-11-19T20:31:40Z
updated_at: 2026-11-22T04:31:13Z
---

## Review

**Symptom**: I add a comment and quit at once; it is kept without its commit or diff snippet.

**Decision: an add waits up to 0.5 s for Git, then saves the comment with its commit and diff snippet, or refuses it.**
- a Git error or timeout saves nothing, names the failed Git command, keeps the typed text [E8]
- ~10 ms after Enter [E13]; a hung Git freezes Neovim 0.5 s, 1 s if its child holds the pipe [E12]

| Situation | What you'll see |
|---|---|
| Quit right after an add | commit and diff snippet kept |
| Git fails or takes over 0.5 s | nothing saved; ERROR `quickfix-review: ISSUE comment was not added (git diff HEAD: <git's error>); the text is in register "` |
| Outside Git, no Git, no commit yet | your buffer's lines as the snippet, no commit |
| `:qa` or a delete typed meanwhile | runs after the add [E12] |

**Breaks or can't be undone:** no adds while Git fails in a repository; stored data unchanged [E6][E7].

**Not in this bean:** a crash: not planned.

**My choices, unconfirmed:**
- 0.5 s for all of one add's Git work, not per command.
- a `safe.directory` refusal (exit 128) counts as outside Git, as today [E9].
- a first commit (no `HEAD~1`) is not a failure [E15].
- Git hanging on the file's repository: refused, as is every add in that folder for 5 s [E9].
- the message; ERROR for Git refusals only.

**Root cause**: a background Git callback logs the context after the add is on disk [E1][E2][E3]; exit runs no event loop, so it never runs [E4][E14].

```
add_comment        store.add (buffer snippet, no commit)   git rev-parse/diff start
:qa                VimLeavePre: store.flush                 Neovim exits
(never)            git callback -> store.set_context (commit, diff snippet)
```

**Reproduction**: commit 2 changes line 2 of `f.txt`; headless Neovim opens it, adds an ISSUE there (`vim.fn.input` stubbed), `qa!`. Reread: no commit, `snippet_source` `buffer` [E14]; after `sleep 500m`: commit, `diff`.

**Expected**: the same without the sleep.

## The edit

### Commit 1: Pin the replay of an add followed by its Git-context update

A test only, green on the current code: a review written by today's two-step add still loads with its context after commit 2 removes the writer.

### Commit 2: Capture a comment's Git context before its add is written

An add captures its Git context synchronously, within one time limit for the whole capture, and writes it in its one add event, or writes nothing when Git fails.

- **The interface**: `context.capture(file, start_line, end_line, bufnr)` returns the context, or nil and `<step>: <message>`: the step as `git diff HEAD`, the message git's first stderr line or `timed out after 0.5 s`. Its Git calls, the repository lookup on a cache miss included, share `CAPTURE_TIMEOUT_MS = 500`; a call with nothing left has timed out. `utils.git(dir, args, env, timeout_ms)` returns the lines, or nil and that message; the fourth argument replaces `on_done`, nil meaning `GIT_TIMEOUT_MS` for the `git show` caller [E5].
- **Not failures**: the lookup answering "not a repository" [E9]; `rev-parse --verify --quiet HEAD` exiting 1 with no output (no commit: no diffs); `diff HEAD~1` exiting non-zero but not timed out (then `diff HEAD`) [E15]. A lookup with no answer is a failure, step `git rev-parse --show-toplevel`.
- **Where it hooks in**: `edit.lua` `M.add_comment` calls `context.capture(...)` in its `store.with_location`; an error skips `store.add` and takes the refused-add branch, at ERROR level [E8]. `context.capture_async`, `diff_hunk_async`, the background branch of `utils.git`, `store.set_context`, `store.new_id` and `store.review_key` go [E10][E11]. `VimLeavePre` and `handlers.update` stay untouched.
- **Rules**: wait only through `SystemObj:wait`, which runs fast events only; a result with code 124, or `nil`, is a timeout [E12]. `capture` returns every error, a failed `vim.system` spawn included: `with_location` re-raises, which would lose the text [E8].

This replaces `test/test_sync.lua`'s two background-capture tests.

## Verify

### Tests

- `scripts/test.sh test/test_sync.lua` → exit 0
- `scripts/test.sh` → exit 0

- [ ] (commit 1) old review replays: an events file with an add holding a buffer snippet and an `update` setting `context` with a commit → the loaded comment has that commit and `snippet_source` `diff`
- [ ] (commit 2) quit right after adding (the Reproduction): a child Neovim adds a comment on a changed line of a Git file and runs `qall!` at once → the comment has a commit and `snippet_source` `diff`; the journal has one `add` and no `update`
- [ ] (commit 2) Git slower than the limit: a stub that runs `exec sleep 5` for `git rev-parse HEAD` → `add_comment` returns in under 1 s; no event logged; one ERROR naming `git rev-parse HEAD` and `timed out after 0.5 s`; register `"` holds the text, and the next add prompt on that line offers it
- [ ] (commit 2) only the diff is late, or a stub `git diff HEAD~1` exits 128 with `fatal: boom` and `git diff HEAD` too → no event logged; the ERROR names `git diff HEAD~1` with `timed out after 0.5 s`, or `git diff HEAD` with `fatal: boom`; a hung `git rev-parse --show-toplevel` → refused naming it, and a second add in that folder within 5 s refused at once
- [ ] (commit 2) outside Git, with no `git` on `PATH`, and in a repo with no commit → added with the buffer snippet and no commit, no message but the added line
- [ ] (commit 2) on the repo's first commit (no `HEAD~1`) → added with the commit and `snippet_source` `diff`

### Manual

- With `M.add_comment` back on the background capture, the quit test fails (no commit).

### Code review

- `M.add_comment` writes exactly one event per comment, none when Git fails, and nothing in the add waits other than `SystemObj:wait`.

## Do not

- Do not wait on a `vim.system` callback with `vim.wait`: it runs timers and scheduled callbacks, a store sync among them, in the middle of the add.
- Do not give each Git call its own `GIT_TIMEOUT_MS` [E5]: three calls make the 6 s freeze pq74 removed.
- Do not count a first commit's failing `diff HEAD~1`, or a repo with no commit, as a Git failure: every comment there would be refused.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/edit.lua` `M.add_comment` passes `context.capture_async`'s return to `store.add`, which writes the add before returning; its callback calls `store.set_context`.

**E2.** `lua/quickfix-review/context.lua` `M.capture_async`:
1. `prepare` calls `utils.git_toplevel`, synchronous on a cache miss, dropping `transient`;
2. returns the buffer snippet;
3. in Git, by callbacks, runs `rev-parse HEAD` and, for an unmodified normal buffer, `diff HEAD~1`, then `diff HEAD` if no hunk.

**E3.** `lua/quickfix-review/store.lua` `M.set_context` logs an `update` of `context`.

**E4.** `lua/quickfix-review/init.lua` `VimLeavePre` calls only `store.flush()`: no Git, no `vim.wait`.

**E5.** `lua/quickfix-review/utils.lua` `M.git` gives each call `GIT_TIMEOUT_MS` (2000) and drops stderr; `edit.lua`'s `git show` calls it synchronously.

**E6.** `lua/quickfix-review/store/record.lua` `M.normalize` and `storage.serialise` keep an add's `context`.

**E7.** `lua/quickfix-review/reduce.lua` `handlers.update` copies each `set` key but `id`.

**E8.** `lua/quickfix-review/edit.lua` `M.add_comment`, refused, keeps the text as that range's next-prompt draft and in register `"`, and warns `<TYPE> comment was not added (<reason>); the text is in register "`; `store.with_location` re-raises errors.

**E9.** `lua/quickfix-review/utils.lua` `git_toplevel` caches per file path; nil outside Git, without git, or on exit 128; nil and `transient` when its call (1 s timeout) had no answer, and for `RETRY_NS` (5 s) after in that folder.

### Lists

**E10.** Callers of the code commit 2 removes, in `lua`, `test`.
```sh
rg -n --sort path "store\.(set_context|new_id|review_key)\(|context\.capture_async\(" lua test | cut -d: -f1,2
```
```expect
lua/quickfix-review/edit.lua:186
lua/quickfix-review/edit.lua:195
lua/quickfix-review/edit.lua:196
```

**E11.** `utils.git` calls with a callback in `lua`.
```sh
rg -n --sort path "utils\.git\(.*function" lua | cut -d: -f1,2
```
```expect
lua/quickfix-review/context.lua:64
lua/quickfix-review/context.lua:162
```

### Outside

**E12.** Neovim 0.12.6 `runtime/lua/vim/_core/system.lua` `SystemObj:wait(timeout)`, read 2026-11-20: `vim.wait` on fast events; on timeout, kills and waits `timeout` more: code 124, or `nil`. Measured at 500 ms: 503 ms on a hung `git`, 1004 ms if its child held the pipe.

**E13.** Neovim 0.12.6, 2026-11-19: `context.capture` on a changed line, median 8.0 to 12.1 ms over three repos.

**E14.** Neovim 0.12.6, 2026-11-19, the Reproduction: `qa!` skips pending `vim.system` callbacks.

**E15.** git 2.56.0, 2026-11-20: with no commit, `git rev-parse --verify --quiet HEAD` exits 1, silent; on a first commit `git diff HEAD~1 -- f` fails.
