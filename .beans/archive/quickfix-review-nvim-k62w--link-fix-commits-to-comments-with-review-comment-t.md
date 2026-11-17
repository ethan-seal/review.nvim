---
# quickfix-review-nvim-k62w
title: Move the git runner into utils.git and find fix commits by Review-Comment trailers
status: completed
type: feature
priority: normal
created_at: 2026-11-14T02:06:13Z
updated_at: 2026-11-17T02:39:38Z
parent: quickfix-review-nvim-zimx
---

## Review

**Decision: a fix commit names the comments it answers in `Review-Comment:` trailers, and the plugin finds a comment's fix commits by reading them.**
- Nothing is stored on the comment. A commit can name several comments, and several commits can name one comment.
- This bean adds the lookup only. No command calls it yet, so nothing you type or see changes.
- Adding a comment captures its commit and diff hunk as today, and is still added without them when git fails.

| Situation | What you'll see |
|---|---|
| a commit on the checked-out branch has a `Review-Comment:` trailer naming the id (one id per line, or several on a line separated by commas or spaces; the key in any letter case) | the lookup returns that commit with every id it names; several commits come newest first |
| a commit only mentions the id in its subject or body, or names a longer id that starts with it | not returned |
| the fix commit was amended or rebased | the new commit is returned |
| not a git repo, or git fails or times out | the lookup fails with `git log failed` |

**Breaks or can't be undone:** nothing

**Not in this bean:** `:ReviewFix` (quickfix-review-nvim-b841) and `qfr.lua fixes` (quickfix-review-nvim-2vm3), which call the lookup and document the trailer for users; folding the repo-root lookup into the git runner (not planned)

**My choices, unconfirmed:** none

**Background.** The lookup is a new module, `lua/quickfix-review/fixes.lua`. It runs git through the runner that is today the local `git` in `lua/quickfix-review/context.lua` [E1], so commit 1 moves that runner to `lua/quickfix-review/utils.lua`. Comment ids are 16 hex chars (`new_id` in `lua/quickfix-review/store/record.lua`) [E4].

The trailer format, which goes verbatim into the module's header comment:

```
Fix the off-by-one in segment rollover

Review-Comment: 3f9a1c0e5b7d2a48
Review-Comment: 9c2e77a01b4d6f13
```

One id per `Review-Comment:` line is the documented form (what `git commit --trailer 'Review-Comment: <id>'` writes, repeated per id). The reader also accepts `Review-Comment: 3f9a1c0e5b7d2a48, 9c2e77a01b4d6f13`.

## The edit

### Commit 1: Move context.lua's git runner into utils.git

`utils.git(dir, args, env, on_done)` is the plugin's one way to run git for its output: a directory and an argv in, stdout lines or nil out.

- It is the runner of [E1], moved with its comments and unchanged in arguments, results, timeout and background mode.
- `lua/quickfix-review/context.lua` keeps no runner of its own: every git call there goes through `utils.git`. `utils.lua` does not require `context`, so the move adds no require cycle [E3].
- `utils.git_toplevel` keeps its own spawn [E2].

### Commit 2: Find fix commits by Review-Comment trailers in fixes.lua

`fixes` is a read-only query from a comment id to the commits whose trailers name it.

- **Interface**: `fixes.commits(id, opts)` returns the commits reachable from `HEAD` whose `Review-Comment` trailers name `id`, newest first, each `{ sha, subject, ids }` with `ids` every id that commit names; or `nil, 'git log failed'` when `utils.git` returns nil. The two callers (quickfix-review-nvim-b841, quickfix-review-nvim-2vm3) show the list or the error.
- It runs `utils.git(store.root(), args)` with no `env`, so with the user's own git config [E5], and these args, verbatim:
  `log -i -F --grep=<id> --since=<opts.since as an ISO 8601 UTC date> --format=%H%x1f%s%x1f%(trailers:key=Review-Comment,valueonly,separator=%x2C)%x1e`
- `opts.since` is a time in seconds (callers pass the comment's `created_at` minus one day); `--since` is left out when it is nil.
- A trailer value holds ids separated by commas and/or whitespace [E8]; empty pieces are dropped.
- A commit is returned only when `id` equals one of its parsed ids. `--grep` only narrows the walk: it matches the whole message.

## Verify

### Tests

The fix lookup's tests.
```sh
scripts/test.sh test/test_fixes.lua
```
→ exit 0

The context, hunk and sync tests, unchanged by commit 1.
```sh
scripts/test.sh test/test_context.lua test/test_sync.lua test/test_track.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

Commit 1 adds no tests: the context, hunk and sync tests above pin what it must preserve and pass unchanged. `test/test_fixes.lua` is new; its repos are built with no user or system git config and a fixed author and committer, as `git_in` in `test/test_storage_dir.lua` does [E6].

- [ ] (commit 2) trailer forms: two `Review-Comment:` lines; `Review-Comment: <a>, <b>`; `Review-Comment: <a>,<b> ,  <c>`; a `review-comment:` key → the commit is returned for each id named, and its `ids` holds all of them [E7].
- [ ] (commit 2) two fix commits naming the same id → both returned, newest first.
- [ ] (commit 2) body mention only: a commit with the id in its subject or body and no trailer → not returned.
- [ ] (commit 2) id prefix: a commit naming an id that the looked-up id is a prefix of → not returned.
- [ ] (commit 2) amend and rebase: after `git commit --amend`, and after rebasing the fix commit onto another commit → the new sha is returned, the old one is not.
- [ ] (commit 2) no repo: `commits` with the review's root outside any git repo → `nil, 'git log failed'`.

### Manual

- [ ] (commit 2) Remove the parsed-id check in `commits` locally (trust `--grep` alone) and run `scripts/test.sh test/test_fixes.lua` → the body-mention test fails; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

(commit 1) `lua/quickfix-review/context.lua` no longer spawns anything itself.
```sh
grep -c "vim.system" lua/quickfix-review/context.lua
```
→ prints `0`

(commit 1) `lua/quickfix-review/utils.lua` exports the runner.
```sh
grep -cF "function M.git(dir, args, env, on_done)" lua/quickfix-review/utils.lua
```
→ prints `1`

- The timeout, the `env` merge and the background `vim.schedule` in `utils.git` are what `context.lua` had.

## Do not

- Do not store a commit sha on the comment or in a reply. It breaks on amend, rebase and squash, and the journal line holding it could never be in the commit it names.
- Do not use `--all`. A fix is looked for in the history of the checked-out branch, the branch whose journal holds the comment.
- Do not fold `utils.git_toplevel`'s spawn into the runner: it needs the exit status and its retry window, which the runner drops [E2].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/context.lua` `git(dir, args, env, on_done)` is a local function that:
1. runs `git -C <dir> <args>` in argv form through `vim.system`, inside a `pcall`, with a 2000 ms timeout (`GIT_TIMEOUT_MS`) and `env` merged into the inherited environment;
2. returns stdout split into lines (`git_lines`), or nil on a non-zero exit, a timeout or a failure to spawn;
3. with `on_done`, runs in the background instead, returns nothing and calls `on_done(lines or nil)` on the main loop.

**E2.** `lua/quickfix-review/utils.lua` `git_toplevel` spawns `git rev-parse --show-toplevel` itself (in `rev_parse_toplevel`), with a 1000 ms timeout; it reads the exit status to tell a definitive answer from a transient failure and holds a per-directory retry window.

**E3.** `lua/quickfix-review/context.lua` requires `quickfix-review.utils`; `lua/quickfix-review/utils.lua` does not require `quickfix-review.context`.

**E4.** `lua/quickfix-review/store/record.lua` `new_id` returns 16 hex chars.

**E5.** `lua/quickfix-review/store.lua` `root()` returns the project root the review's storage directory belongs to.

**E6.** `test/test_storage_dir.lua` `git_in` runs git with `GIT_CONFIG_GLOBAL=/dev/null` and `GIT_CONFIG_NOSYSTEM=1`.

### Outside

**E7.** git 2.56: the `trailers:key=` format matches the trailer key case-insensitively.
```sh scratch-repo
git commit -q --allow-empty -m "$(printf 'fix\n\nReview-Comment: abc')"
git log -1 --format='%(trailers:key=review-comment,valueonly)'
```
→ prints `abc`

**E8.** git 2.56: `valueonly,separator=%x2C` joins a commit's trailer values with commas, each value as written.
```sh scratch-repo
git commit -q --allow-empty -m "$(printf 'fix\n\nReview-Comment: a\nReview-Comment: b c')"
git log -1 --format='%(trailers:key=Review-Comment,valueonly,separator=%x2C)'
```
→ prints `a,b c`
