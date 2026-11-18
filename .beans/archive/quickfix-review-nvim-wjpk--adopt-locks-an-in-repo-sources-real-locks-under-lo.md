---
# quickfix-review-nvim-wjpk
title: Adopt locks an in-repo source's real locks under local/
status: completed
type: bug
priority: normal
created_at: 2026-11-08T04:37:27Z
updated_at: 2026-11-18T00:45:45Z
parent: quickfix-review-nvim-e143
---

## Review

**Symptom**: `:ReviewAdopt` on another clone's or worktree's `.quickfix-review` leaves a stray `journal.lock` in that directory, which `git add -A` commits, and it does not wait for a Neovim that is writing that review.

**Decision: adopt takes the locks the source review's own writers take, telling an in-repo source from a stdpath one by its marker file.**
- A source with the marker file is locked under its `local/`; any other flat, as today.
- Adopting from an in-repo review adds nothing to that repo's `git status`.
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| `:ReviewAdopt <A>/.quickfix-review`, A being another clone or worktree, opened before or never | its comments are copied; `git status` in A lists nothing new |
| the same while another process holds that review's lock for more than a second | `quickfix-review: Not adopting <dir>: Timed out waiting for the lock <A>/.quickfix-review/local/journal.lock` (or `local/lock`); the current project gets no review |

**Breaks or can't be undone:** nothing

**Not in this bean:** the `qfr.lua adopt` command (quickfix-review-nvim-js0e)

**My choices, unconfirmed:** none

**Terms:** *marker file*: `events/.gitattributes`, the tracked file every in-repo writer creates before its first write [E3]; a never-opened clone has it, a stdpath dir never does. Code: `location.seed_markers`.

**Root cause**: adopt lays every source out as a flat stdpath dir [E1], whose locks are `<src>/lock` and `<src>/journal.lock` [E2]. The writers of an in-repo review hold `<src>/local/lock` and `<src>/local/journal.lock` [E2], so adopt excludes none of them and creates its `journal.lock` outside the git-ignored `local/`.

**Reproduction**: add one comment in repo A, then in an empty repo B run `:ReviewAdopt <A>/.quickfix-review`. `git status` in A lists one new file, `.quickfix-review/journal.lock`, not none. A fresh clone of A, with no `local/` yet, gives the same. With `local/lock` held elsewhere, the adopt still succeeds.

**Expected**: no file appears in A outside `local/`, and the adopt waits for the held lock and then fails [E5].

## The edit

### Commit 1: Lock an adopt's in-repo source under local/

`location_of` in `lua/quickfix-review/store/adopt.lua` becomes the one place that decides a source's layout: the in-repo layout (`location.repo_location`) when the source has the marker file, the flat one otherwise.

- `M.adopt` keeps using `location_of` for every path of the source, so its `refusal` checks and its `lock.with_lock` follow the layout with no other change.
- Before `M.adopt` takes any lock, an in-repo source has its `local/` with `local/.gitignore` seeded, through `location.ensure_tmp` [E4], as a writer's own lock path does [E3]. So no lock file is ever visible to git. A failure returns `false, <err>`.
- That seeding comes after the first `refusal` check: a source that is refused has nothing written to it.
- The comment on `location_of`, the doc comment on `M.adopt` and the file's header say the source is read in its own layout.

## Verify

### Tests

the adopt tests pass.
```sh
scripts/test.sh test/test_storage_dir.lua
```
→ exit 0

the whole suite still passes.
```sh
scripts/test.sh
```
→ exit 0

In `test/test_storage_dir.lua`, next to the adopt tests:

- [ ] (commit 1) adopt from an in-repo source: a review written to through Neovim → its comments are copied; `<src>/journal.lock` and `<src>/lock` do not exist.
- [ ] (commit 1) adopt from a fresh clone: a source with `events/` and the marker file but no `local/` → its comments are copied; `<src>/journal.lock` and `<src>/lock` do not exist, `<src>/local/.gitignore` holds `*`, and `git status --porcelain` in the source repo (hermetic env) lists nothing new.
- [ ] (commit 1) adopt from a locked source: with `<src>/local/lock` held → the adopt returns false with the lock-timeout reason, and the current project has no review afterwards.

### Manual

- [ ] Revert the change to `adopt.lua` locally and run `scripts/test.sh test/test_storage_dir.lua` → the three new tests fail; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

`lua/quickfix-review/store/adopt.lua` lays an in-repo source out with repo_location.
```sh
grep -c "location.repo_location" lua/quickfix-review/store/adopt.lua
```
→ prints `1`

- `location_of` is the only place adopt derives the source's paths.

## Do not

- Do not decide the layout from `local/`: a fresh clone or worktree has none, and would silently be locked flat.
- Do not decide the layout from the directory's name: a `storage_dir` option can name a flat dir `.quickfix-review`, and a copied in-repo dir can be renamed.
- Do not create `local/` in a flat source.
- Do not call `seed_markers` on the source or write anything else in it: adopt never writes to a source's tracked files.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/adopt.lua` `location_of` is `location.stdpath_location`; `M.adopt` builds the source's location with it and passes that to `refusal` and `lock.with_lock`.

**E2.** `lua/quickfix-review/store/location.lua` `stdpath_location` puts `lock` and `flock` at `<dir>/lock` and `<dir>/journal.lock`; `repo_location` puts them at `<dir>/local/lock` and `<dir>/local/journal.lock`.

**E3.** `lua/quickfix-review/store/journal.lua` `M.locked` calls `location.mkdir_for(loc.flock)` and then `location.seed_markers(loc)` before it takes the lock; `seed_markers` creates `events/.gitattributes` for an in-repo location and does nothing for any other.

**E4.** `lua/quickfix-review/store/location.lua` `ensure_tmp` creates an in-repo location's `local/tmp` and seeds `local/.gitignore` with `*`; for any other location it returns nil and creates nothing.

**E5.** `lua/quickfix-review/store/lock.lua` `with_lock` waits `WAIT_MS` (1000) for a lock another process holds, then returns false and `Timed out waiting for the lock <path>`; `M.adopt` returns that as its reason.
