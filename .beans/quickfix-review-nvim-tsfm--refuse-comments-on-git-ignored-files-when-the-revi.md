---
# quickfix-review-nvim-tsfm
title: Refuse comments on git-ignored files when the review is in the repo
status: todo
type: feature
created_at: 2026-11-08T04:29:50Z
updated_at: 2026-11-08T04:29:50Z
---

**Background.** In a git repo the review lives in `<root>/.quickfix-review/`, and `snapshots/` is tracked (store/location.lua `M.repo_location`). Every comment stores a full copy of its file there: `context.anchor` (context.lua:223) calls `snapshots.put` on add (edit.lua:193), and saves re-snapshot through buffer_sync.lua:124 and `:ReviewReanchor` (navigate.lua:134). So a comment on `.env`, or any other ignored file, puts that file's contents into git history on the next `git add -A`. The README only warns about it (README.md "snapshots/ holds a copy of every file you comment on").

**Decision: when the review is in the repo (`loc.in_repo`), refuse to add a comment on a file that git does not let through: one it ignores, or one outside the repo.** Fail closed: if git cannot answer, refuse. Stdpath and `storage_file` reviews are unchanged. Comments already on such a file (e.g. adopted) stay, but saving the file never snapshots it again.

## The edit

1. `location.lua`: add `M.committable(file)`. It returns `true` when the review at `M.resolve()` is not `in_repo`. Otherwise it runs `git -C <root> check-ignore -q -- <abs file>` (hermetic env like utils.git_toplevel). Exit 1 (not ignored) → `true`. Exit 0 (ignored) → `false, 'ignored'`. Anything else (128: outside the repo, or git failed) → `false, 'outside'` or `false, <stderr>`. A file outside `<root>` returns `false, 'outside'` without running git.
2. `edit.add_comment` (edit.lua:124), right after the "does not show a file" check (:141-145) and **before** the prompt, so no typed text is lost: when `committable(file)` is false, warn `quickfix-review: not adding a comment on <rel path>: git ignores it, and its snapshot would be committed in .quickfix-review/snapshots` (or `...: it is outside the repo, ...`) and return. `add_comment_cycle` and `add_comment_visual` go through it.
3. `store.add` (store.lua:168): the same check, so the Lua API and the CLI can't bypass it. Return `false, <the same message>`.
4. Saving and re-anchoring: in buffer_sync.lua (the `snapshots.put` at :124) and `navigate.reanchor` (:134), skip the snapshot and the anchor updates when the file is not committable. Comments on it keep their stored anchor. Run the check once per save, not once per comment.
5. Docs: replace the README warning about `snapshots/` with the rule (no comments on ignored files or files outside the repo when the review is in the repo), and update the matching text in doc/quickfix-review.txt.

## Checklist

- [ ] Tests run git hermetically (`GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_NOSYSTEM=1`), as in test/test_storage_dir.lua `git_in`.
- [ ] Repo with `.gitignore` holding `.env`: `add_comment` on `.env` warns once, never prompts (stub `vim.ui.input` to fail the test if called), and leaves `.quickfix-review/snapshots/` and `events/` unchanged.
- [ ] `store.add` on `.env` returns false with the message, and nothing is written.
- [ ] A file under a dir that is ignored (`build/` in `.gitignore`) is refused too.
- [ ] A file outside the repo root is refused.
- [ ] `git check-ignore` stubbed to exit 128: the add is refused (fails closed).
- [ ] A tracked or untracked-but-not-ignored file is accepted, and its snapshot is written.
- [ ] Non-git project (stdpath review): commenting on a file matched by a `.gitignore` in a parent with no repo is accepted, as today.
- [ ] A comment planted on `.env` in the journal: saving `.env` writes no snapshot and no `update` event.
- [ ] Remove the check in `store.add` and confirm the `store.add` test fails.
- [ ] `scripts/test.sh` passes.

## Do not

- Do not check after the prompt: a refusal there throws away what the user typed.
- Do not fail open when git errors. The point is that a secret never reaches `snapshots/`.
- Do not delete the snapshots of comments that already exist on ignored files. GC removes them once nothing references them, and deleting them here would orphan the anchors.
- Do not cache the answer for the session. A `.gitignore` edit has to take effect without a restart.
