---
# quickfix-review-nvim-e143
title: Adopt from the command line, safely on an in-repo source
status: completed
type: epic
priority: normal
created_at: 2026-11-16T22:29:01Z
updated_at: 2026-11-18T00:59:02Z
---

## Review

**Decision: adopting another directory's review moves out of the editor into `qfr.lua adopt`, and is safe on a source that is another clone's in-repo review.**
- Adopt takes the source review's real locks, so it adds nothing to that repo's `git status` and waits for a Neovim writing it.
- `qfr.lua adopt <dir>` becomes the one way to adopt; the moved-to-repo warning and `scripts/adopt-stdpath.lua` point at it.
- What adopt copies and when it refuses do not change.

**Breaks or can't be undone:** `:ReviewAdopt` and `require('quickfix-review').adopt()` are removed (quickfix-review-nvim-8bs7); a user's mapping or script that calls them breaks.

**Background.** The copy is `M.adopt` in `lua/quickfix-review/store/adopt.lua`, wrapped with the load and the message by `M.adopt` in `lua/quickfix-review/store.lua`, which `:ReviewAdopt` and `scripts/adopt-stdpath.lua` reach. The warning shown on opening a project with an old stdpath review is built by `moved_to_repo` in `lua/quickfix-review/store/migrate.lua`.

## Subtasks

In dependency order.

| Bean | What | Files touched | Workable today |
|---|---|---|---|
| quickfix-review-nvim-wjpk | adopt locks an in-repo source under its `local/` | `store/adopt.lua` | yes |
| quickfix-review-nvim-js0e | add `qfr.lua adopt <dir>`; `:ReviewAdopt` stays | `cli.lua`, `scripts/qfr.lua`, README, help | after quickfix-review-nvim-45i7 |
| quickfix-review-nvim-8bs7 | point the warning and `adopt-stdpath.lua` at `qfr.lua adopt`; remove `:ReviewAdopt` and its Lua function | `store/migrate.lua`, `scripts/adopt-stdpath.lua`, `plugin/quickfix-review.lua`, `init.lua`, `store.lua`, README, help, `doc/tags` | after wjpk and js0e |

quickfix-review-nvim-45i7 (the help's `qfr.lua` section) is in epic quickfix-review-nvim-fvlq.

## Shared hazards

- Remove `:ReviewAdopt` only in quickfix-review-nvim-8bs7, after the warning names its replacement; until then a user told to run it must find it.
- Tell an in-repo source from a stdpath one by its marker file, `events/.gitattributes`, not by its path.

## Acceptance

- [ ] `nvim --clean -l scripts/qfr.lua adopt <dir>` copies a review from a stdpath dir, another clone or another worktree, and `git status` in that clone lists nothing new.
- [ ] The moved-to-repo warning gives a pasteable `qfr.lua adopt` command.
- [ ] `:ReviewAdopt` is gone from the plugin, README, help and `doc/tags`.
