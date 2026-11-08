---
# quickfix-review-nvim-wjpk
title: Adopt locks an in-repo source's real locks under local/
status: todo
type: bug
created_at: 2026-11-08T04:37:27Z
updated_at: 2026-11-08T04:37:27Z
---

**Symptom**: `:ReviewAdopt <repo>/.quickfix-review` (an in-repo review as the source, e.g. one copied from another clone or worktree) locks `<src>/lock` and `<src>/journal.lock`. The live writers of that review hold `<src>/local/lock` and `<src>/local/journal.lock`, so adopt excludes nobody, and it leaves a stray `<src>/journal.lock` outside `local/` that `git add -A` commits.
**Root cause**: `lua/quickfix-review/store/adopt.lua:31` hardcodes `local location_of = location.stdpath_location`, and `M.adopt` (adopt.lua:171) builds the source location with it. `refusal` (adopt.lua:138) and the `lock.with_lock(old, ...)` at adopt.lua:176 then use those flat paths.
**Reproduction**: make an in-repo review in repo A (one comment), `cd` to an empty repo B, run `store.adopt('<A>/.quickfix-review')`. Check `<A>/.quickfix-review/journal.lock` exists afterwards. While another process holds `<A>/.quickfix-review/local/lock`, the adopt still succeeds.
**Expected**: adopt takes the same locks the source's writers take, waits for them like any writer (`with_lock` already waits `WAIT_MS` and then fails), and creates nothing outside the source's `local/`.

**Decision: pick the source's layout from what is on disk.** A source dir that has a `local/` subdir is in-repo and read with `location.repo_location`; any other is read with `location.stdpath_location`. No new waiting logic: the existing timeout is the behavior.

## The edit

```lua
-- lua/quickfix-review/store/adopt.lua:29-31
--- The paths of the review in storage dir `dir`, laid out as location.resolve
--- lays out a stdpath dir (the source of an adopt is always read so)
--local location_of = location.stdpath_location
+-- The paths of the review in storage dir `dir`, as its writers lay it out:
+-- in-repo (locks, checkpoints and refs under local/) when it has local/,
+-- else the flat stdpath layout. Adopt must take the locks those writers take.
+local function location_of(dir)
+  if vim.fn.isdirectory(dir .. '/local') == 1 then return location.repo_location(dir) end
+  return location.stdpath_location(dir)
+end
```

`location.repo_location` is already public (location.lua:104). Update the doc comment on `M.adopt` (adopt.lua:155-158) if it says the source is a stdpath dir.

## Checklist

- [ ] Edit applied; `location_of` is the only place adopt derives source paths.
- [ ] New test in `test/test_storage_dir.lua` (next to the adopt tests, ~:1460-1850): adopt from an in-repo source copies its comments, and afterwards `<src>/journal.lock` and `<src>/lock` do not exist.
- [ ] New test: with `<src>/local/lock` held (mkdir it), `store.adopt(src)` returns false with the lock-timeout reason, and the target has no review afterwards.
- [ ] Negative check: revert the edit locally, and both new tests fail.
- [ ] Existing stdpath-source adopt tests still pass: `scripts/test.sh` all green.

## Do not

- Do not decide the layout from the path name (`.quickfix-review` basename) — a `storage_dir` option can name a flat dir anything, and a copied in-repo dir can be renamed. Use `local/`.
- Do not create `local/` in the source to "fix" a flat source: adopt only reads the source and its locks.
