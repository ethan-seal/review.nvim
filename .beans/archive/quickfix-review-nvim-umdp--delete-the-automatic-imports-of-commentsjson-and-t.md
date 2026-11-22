---
# quickfix-review-nvim-umdp
title: Stop automatically importing legacy review files
status: completed
type: task
priority: normal
created_at: 2026-11-20T05:19:58Z
updated_at: 2026-11-22T14:24:41Z
parent: quickfix-review-nvim-m7wa
blocked_by:
    - quickfix-review-nvim-njq9
---

## Review

**Decision: stop importing old review files automatically.**
- An old file is never read, moved or changed.
- Comments already imported into a journal still load [E3].
- Also gone: the read-only `comments.json` view in an unwritable directory and the "reappeared" warning.

| Situation | What you'll see |
|---|---|
| No journal yet, and a `comments.json`, the old `quickfix-review.json` (or `.pre-log.bak`) or an existing `storage_file` JSON | An empty review, no message; the file untouched |
| The same, in an unwritable directory | An empty review; a change fails with `Could not lock ...` |
| Git project whose old `stdpath('data')` dir holds only a `comments.json` | No warning |
| The same, with a readable review | Today's "is now kept in ..." warning, naming `qfr.lua adopt` |

**Breaks or can't be undone:** a review with comments only in an old file opens empty. The README names the last version that imports those files [E9].

Historical import events are handled separately in quickfix-review-nvim-bjt8. Ordinary add events with the legacy `text` field still load [E7].

**My choices, unconfirmed:**
- The README names commit 9dfd10a (or the last before this); no tag.
- A dir with only a `comments.json` is empty to the "is now kept in ..." warning, `scripts/adopt-stdpath.lua` and `qfr.lua adopt`.
- An unreadable old review's warning becomes: `this project's review is now kept in <dir>; the old review at <dir> can't be read, so qfr.lua adopt can't bring it over; it is left as it is`.

**Background**: `store/migrate.lua` `init_storage` runs the read-only view, migration and import [E1]; `store/sync.lua` calls and guards it [E2]. `moved_to_repo` stays [E4].

## The edit

### Commit 1: Remove the automatic import from the legacy global file

`migrate.lua` loses `import_legacy`, `legacy_review`, `is_broad_root` and the import-tried and import-failed tables; `M.import_failed` and the refusal in `sync.mutate_at` that reads it go. `config.legacy_storage_file` goes. `journal.replay` loses its `ids` and `records` arguments and `reduce.event_ids` goes: `legacy_review` is their one production caller [E6]. `moved_to_repo` only warns now; its return value has no reader. README, `doc/quickfix-review.txt` and `docs/journal.md` lose the global-file sections, and the `storage_dir`, `storage_file` and CLI text that mentions this import; the README says how to import with the older version.

### Commit 2: Remove the comments.json migration and the read-only view

`migrate.lua` keeps only `M.open` and `moved_to_repo`: with no journal, `open` runs `moved_to_repo` (per-project locations only) and shows an empty review. Everything that exists only for reading a JSON file goes: the read-only journal mode and its sync and maintenance checks, the reappeared check, the journal's set of import hashes, `storage.parse` and `storage.upgrade` [E8], the `.pre-log.bak` name, the `path` of a location with `store.path` [E5], and the "comments.json beside it is migrated again" advice in the bad-header error. Docs as in commit 1, including the `qfr.lua adopt` entry.

## Verify

### Tests

```sh
scripts/test.sh test/test_storage_dir.lua test/test_persistence.lua test/test_schema.lua test/test_reduce.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) global file ignored: a legacy global file holding comments inside the project, with no journal: empty review, no notification, no `events/` written, the file's bytes unchanged; the first add starts a journal holding only that comment.
- [ ] (commit 2) comments.json ignored: a `comments.json` (and a `storage_file` pointing at an existing JSON file) with no journal: empty review, no notification, the file unchanged and not renamed, also after the first add and the syncs after it.
- [ ] (commit 2) old dir with only comments.json: an in-repo project whose stdpath dir holds only a `comments.json` gets no "is now kept in" notification.
- [ ] (commit 2) unwritable dir: a `comments.json` in an unwritable storage dir shows an empty review, and an add returns false with one `Could not lock` error.
- [ ] (commit 2) A journal with a previously written import and an ordinary add loads both comments across a restart.

The existing tests of the read-only view, the migration, the reappeared warning, the global import and the CLI import notice are deleted, as are `test/test_reduce.lua`'s `event_ids` tests and `test/test_sealing.lua`'s checks of replay ids and records (commit 1); `test/test_storage_dir.lua`'s `store.path()` checks of where storage goes check `store.events_dir()` instead; `test/test_schema.lua`'s direct `storage.upgrade` tests go with it, and schema tests that loaded records through `comments.json` load them through add events in a seeded journal instead (commit 2).

### Manual

- Put the call to `import_legacy` back in `init_storage` and run the commit 1 test: it fails on the notification. Not a test: it needs the deleted code.

### Code review

Production paths for automatic import and the read-only view are gone:
```sh
rg -n "legacy_storage_file|import_legacy|migrate_json|load_readonly|check_reappeared|readonly|pre-log|has_import|event_ids" lua scripts
```
→ exit 1

- A review with no journal reads nothing but its segment list and, in the repo, the old stdpath dir.

## Do not

- Do not delete, rename or rewrite a legacy file from the new code; the user may still import it with the older version.
- Do not remove the `storage_file` option: it still places the journal.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/migrate.lua` `init_storage`, in order:
1. a `comments.json` in an unwritable dir: `load_readonly`;
2. else a `comments.json` (or the `storage_file`): `migrate_json` writes an import event and renames the file `.pre-log.bak` (not the legacy global file);
3. else, unless `storage_file` is set or `moved_to_repo` finds an old review: `import_legacy`.

`M.open` calls it only with no segment.

**E2.** `lua/quickfix-review/store/sync.lua` `sync_data` calls `migrate.open` on a stale read or `opts.full`, and `migrate.check_reappeared` after such a load or change; `mutate_at` refuses a change on `journal.readonly_error` or, starting a journal, `migrate.import_failed(loc)`.

**E3.** `lua/quickfix-review/reduce.lua` `handlers.import` adds an import event's records; in `lua` and `scripts` only `migrate_json` and `import_legacy` (via `journal.create`'s `events`) and `journal.load_readonly` make one.

**E4.** `lua/quickfix-review/store/migrate.lua` `moved_to_repo` warns once per root when the old stdpath dir has a review (`location.has_review`, counting a `comments.json`), naming the adopt command, or "before the v3 journal" if unreplayable.

**E5.** `lua/quickfix-review/store/location.lua` gives every location a `path` (its `comments.json` or `storage_file`); read by `has_review`, `adopt.lua` `empty_journal`, `journal.readonly_error`, `store.path` and `migrate.lua`.

**E6.** `lua/quickfix-review/store/journal.lua` `replay` collects ids and records (via `reduce.event_ids`) only when passed `ids`/`records`; besides `test/test_sealing.lua`, only `legacy_review` passes them.

**E7.** `lua/quickfix-review/store.lua` `add` normalises with `record.normalize`, which parses a legacy `text` field via `storage.parse_text`.

### Lists

**E8.** Only `lua/quickfix-review/store/migrate.lua` calls `storage.parse`.
```sh
rg -l "storage\.(parse|upgrade)\(" lua scripts
```
→ prints `lua/quickfix-review/store/migrate.lua`

### Outside

**E9.** Per the user, 2026-11-19: no per-project `comments.json` here; old global files moved to `~/.local/share/quickfix-review-legacy/`; public repo, no stars or forks. 2026-11-20: no `"op":"import"` in `~/.local/share/nvim/quickfix-review`, `~/Programming/*/.quickfix-review` or (per the user) the laptop; the moved backup holds three, all empty.
