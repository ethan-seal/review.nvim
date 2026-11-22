---
# quickfix-review-nvim-tsfm
title: Refuse comments on git-ignored files when the review is in the repo
status: todo
type: feature
priority: normal
created_at: 2026-11-08T04:29:50Z
updated_at: 2026-11-21T14:35:34Z
parent: quickfix-review-nvim-jto9
---

## Review

**Decision: a review stored in the repo refuses new comments on files git ignores or that are outside the repo.**
- A secret leaking into version control: every comment stores a full copy of its file in the tracked `.quickfix-review/snapshots/`, so a comment on `.env` puts that file in git history on the next `git add -A` [E1][E2].
- The refusal is a warning before the prompt. The Lua API returns false with the same message and writes nothing.
- Fails closed: when git cannot answer, the comment is refused.
- Nothing else changes: files git does not ignore (also through a symlinked repo path), reviews stored outside the repo (stdpath, `storage_dir`, `storage_file`), and comments already on such a file.

| Situation | What you'll see |
|---|---|
| comment on a file git ignores (by `.gitignore`, an ignored dir, `.git/info/exclude` or your global excludes) | no prompt; `quickfix-review: not adding a comment on <rel path>: git ignores it, and its snapshot would be committed in .quickfix-review/snapshots` |
| comment on a file outside the repo | no prompt; `quickfix-review: not adding a comment on <rel path>: it is outside the repo, and its snapshot would be committed in .quickfix-review/snapshots` |
| git fails or times out while checking | no prompt; `quickfix-review: not adding a comment on <rel path>: git could not check it: <git's error>` |

**Breaks or can't be undone:** nothing

**Not in this bean:** not re-snapshotting such a file on save and `:ReviewReanchor` (quickfix-review-nvim-25nl); removing snapshots or secrets already committed in `snapshots/` (not planned).

**My choices, unconfirmed:** the wording of the three messages; a file outside the repo is refused without asking git.

**Background.** `README.md` only warns about this today [E8]. The editor's add is `add_comment` in `lua/quickfix-review/edit.lua`, which prompts and then snapshots [E3]; the Lua API's is `add` in `lua/quickfix-review/store.lua` [E4]. `test/test_storage_dir.lua` leaves its repos' file untracked [E9] and adds from the editor once [E10].

## The edit

### Commit 1: Pin that tracked, symlinked-root and outside-git files stay commentable

Tests only, in `test/test_storage_dir.lua`: repos built with its `git_in`, comments added from the editor with the prompt stubbed, as `test/test_comments.lua` adds them. They pass before and after commit 2.

### Commit 2: Refuse comments on git-ignored files when the review is in the repo

`committable(file)` in `lua/quickfix-review/store/location.lua` answers one question: may a snapshot of this file be committed with the review that `resolve()` gives?

- **Interface**: returns `true`, or `false` and the case: ignored, outside, or git's error text. Both callers turn the case into the table's message.
- A review that is not in the repo [E7] is `true`, without running git.
- Outside is decided by `utils.is_under` against the location's root [E5], before git, which would only answer it with an error [E13]. A repo opened through a symlink must not make every file outside.
- Otherwise it asks `git -C <root> check-ignore -q -- <absolute file>`, run as `utils.git_toplevel` runs git: the user's own environment and config, and a 1000 ms timeout [E6]. Exit 1 is `true` [E11], exit 0 is ignored [E12], anything else (a timeout or a failed spawn included) is git's error.
- Nothing is cached: each call asks git.

Where it hooks in:

- `edit.add_comment`: after the "does not show a file" check and before the prompt [E3]. `add_comment_cycle` and `add_comment_visual` reach it there.
- `store.add`: before `mutate`, so git never runs with the review's lock held [E4]. A refusal returns `false, <the message>`.

## Verify

### Tests

The storage-dir and comment tests pass.
```sh
scripts/test.sh test/test_storage_dir.lua test/test_comments.lua
```
→ exit 0

The whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

Commit 2's tests build their repos with `git_in` too.

- [ ] (commit 1) tracked, untracked and symlinked root: in a repo, comment on a committed file, on an untracked file git does not ignore, and on a committed file after `cd` into a symlink to the repo → each is added, and `.quickfix-review/snapshots/` gains its snapshot.
- [ ] (commit 1) outside git: a project dir that is not a repo, under a parent dir whose `.gitignore` lists the file → the comment is added.
- [ ] (commit 2) ignored: `.env` listed in `.gitignore`, and a file under `build/` with `build/` listed; `add_comment` on each, with `vim.fn.input` stubbed to fail the test if called → one warning with the table's message, and `snapshots/` and `events/` unchanged. `store.add` on `.env` → false with the same message, nothing written.
- [ ] (commit 2) global excludes: `GIT_CONFIG_GLOBAL` in the test process's env (so the plugin's git inherits it) points at a config whose `core.excludesFile` lists `secret.txt` → `store.add` on `secret.txt` returns false.
- [ ] (commit 2) outside the repo: `add_comment` on a file outside the repo root → the table's warning, no prompt, nothing written.
- [ ] (commit 2) fails closed: `git check-ignore` stubbed to exit 128, `add_comment` on a committed file → the table's warning with git's error, nothing written.

### Manual

- [ ] Remove the check in `store.add` locally and run `scripts/test.sh test/test_storage_dir.lua` → the ignored test fails; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

- No add from the editor reaches `snapshots.put` for an in-repo review without `committable` having said yes for that file in the same call.
- The commit 1 tests pass unchanged after commit 2.

## Other steps

- [ ] (commit 2) Docs: replace the `README.md` warning about `snapshots/`, and the matching WARNING in `doc/quickfix-review.txt`, with the rule: no comments on ignored files or files outside the repo when the review is in the repo.

## Do not

- Do not give the plugin's `check-ignore` a hermetic env (`GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_NOSYSTEM`), as the tests' `git_in` does. A `.env` ignored only by the user's global excludes would pass, and its snapshot would be committed.
- Do not check after the prompt: a refusal there throws away what the user typed.
- Do not delete the snapshots of comments already on ignored files. GC removes them once nothing references them.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/location.lua` `repo_location`: an in-repo review's snapshots are in `<dir>/snapshots`, beside the self-ignoring `local/`, not under it.

**E2.** `lua/quickfix-review/context.lua` `anchor`: given no `pre`, it stores the buffer's whole content through `snapshots.put`.

**E3.** `lua/quickfix-review/edit.lua` `add_comment`, in order:
1. warns and returns for a buffer that is not a file, or that shows no file;
2. prompts for the text;
3. calls `context.anchor`, then `store.add`.

`add_comment_cycle` and `add_comment_visual` both call it.

**E4.** `lua/quickfix-review/store.lua` `add`: builds and writes its event inside `mutate`, and takes no snapshot.

**E5.** `lua/quickfix-review/utils.lua` `is_under`: resolves symlinks in both the path and the root before comparing.

**E6.** `lua/quickfix-review/utils.lua` `rev_parse_toplevel`: runs git through `vim.system` with `{ text = true, timeout = 1000 }` and no `env`.

**E7.** `lua/quickfix-review/store/location.lua` `resolve`: sets `in_repo` only for the default dir of a git toplevel, and stores `root` as a realpath.

### Lists

**E8.** `README.md` has one warning that snapshots/ copies every commented file.
```sh
grep -cF "holds a copy of every file you comment on" README.md
```
→ prints `1`

**E9.** `test/test_storage_dir.lua` make_repo never runs git add.
```sh
grep -A8 -F "local function make_repo(name)" test/test_storage_dir.lua | grep -c "git(.*'add'"
```
→ prints `0`

**E10.** `test/test_storage_dir.lua` names add_comment once.
```sh
grep -c "add_comment" test/test_storage_dir.lua
```
→ prints `1`

### Outside

**E11.** git 2.56: check-ignore exits 1 for a file that is not ignored.
```sh scratch-repo
touch a
git check-ignore -q a
```
→ exit 1

**E12.** git 2.56: check-ignore exits 0 for an ignored file.
```sh scratch-repo
echo a > .gitignore
git check-ignore -q a
```
→ exit 0

**E13.** git 2.56: check-ignore exits 128 for a path outside the repo.
```sh scratch-repo
git check-ignore -q /etc/passwd
```
→ exit 128
