---
# quickfix-review-nvim-pnil
title: Registry of project roots for cross-project review lookup
status: todo
type: feature
priority: normal
created_at: 2026-11-07T20:54:55Z
updated_at: 2026-11-17T02:26:21Z
blocked_by:
    - quickfix-review-nvim-8w27
---

## Review

**Decision: keep one list, outside the repos, of every repo that holds a review, and add a command that prints it.**
- A repo's review is in the repo, so no one place lists every project's review: listing the plugin's data dir shows only reviews kept outside a repo [E1].
- The list is `roots.json` in that data dir (`~/.local/share/nvim/quickfix-review/`), and `nvim --clean -l scripts/qfr.lua roots` prints it.
- It names roots only. Comments stay in the repos, and reviews kept outside a repo are not listed. Nothing else changes.

| Situation | What you'll see |
|---|---|
| the first change to a repo's review in a session | `roots.json` gains, or refreshes, that repo's entry `{ "root", "dir", "last_seen" }`; later changes in the session leave it alone |
| `qfr.lua roots` | on stdout, a JSON array of the entries whose `dir` still exists, sorted by `root` (`[]` when there are none); exit 0 |
| `roots.json` cannot be written | the change to the review is made as usual; one warning per session, `quickfix-review: could not record <root> in <path of roots.json>: <err>` |

**Breaks or can't be undone:** nothing

**Not in this bean:** listing comments across projects; registering a repo whose review is only read or adopted, never changed here (both not planned).

**My choices, unconfirmed:**
- The file's name and place, and that it is a JSON array of the same entries `roots` prints.
- `last_seen` is the Unix time in seconds of that first change.
- A failed write is tried again on the session's next change to that review, and the warning's wording.
- `roots` never removes a missing entry from the file; it only leaves it out of its output.

**Background.** Every change to a review goes through `mutate` in `lua/quickfix-review/store.lua` [E4]. `main` in `lua/quickfix-review/cli.lua` runs the headless commands [E5]; it has no `roots` [E8], and nothing writes `roots.json` [E9].

## The edit

### Commit 1: Record an in-repo review's root in roots.json on its first change

The registry is a set of in-repo review roots, kept in one JSON file under `stdpath('data')/quickfix-review/` that every Neovim on the machine shares. It is a new module, `lua/quickfix-review/store/roots.lua`.

- **Interface**:
  - `register(loc)` sets the entry for `loc.root`, for an in-repo location only, at most once per session per root. Returns ok, err; the store warns once on an error and otherwise ignores it.
  - `list()` returns the entries whose `dir` exists, sorted by `root`. A missing or unreadable file is an empty list. Its caller is the `roots` command.
- **Where it hooks in**: `mutate` in `store.lua` [E4] calls `register` with the change's location after a change that succeeded. A change that was refused or failed registers nothing.
- The read, the change and the write of `roots.json` happen under one hold of the registry's own lock, taken with `lock.with_lock` on the paths `roots.lock` and `roots.json.lock` beside the file [E2], and the write is `storage.atomic_write` [E3]. Two Neovims registering at once must both end up in the file.
- The registry's lock is never taken while the review's lock is held.
- `scripts/adopt-stdpath.lua` shares the directory and already skips what is not a project dir [E6]: leave it untouched.

The file, verbatim in shape:

```json
[{"root":"/home/me/src/app","dir":"/home/me/src/app/.quickfix-review","last_seen":1762548895}]
```

### Commit 2: Add qfr.lua roots

`roots` is a read-only command of the headless CLI: it prints `roots.list()` as a JSON array on stdout and exits 0, and takes no arguments (any is a usage error, exit 2, as for the other commands [E5]). It is listed in `USAGE` and in the header comment of `cli.lua`.

## Verify

### Tests

The CLI tests pass.
```sh
scripts/test.sh test/test_cli.lua
```
→ exit 0

The whole suite passes.
```sh
scripts/test.sh
```
→ exit 0

All in `test/test_cli.lua`, whose child Neovims already get a temp `stdpath('data')` [E7] and whose repos are built hermetically.

- [ ] (commit 1) two repos: a comment added in each of two temp repos → `roots.json` holds two entries, each with its repo's `root` and `dir` and a `last_seen`.
- [ ] (commit 1) outside a repo: a comment added in a dir that is not a git repo → no `roots.json` is written.
- [ ] (commit 1) unwritable registry: the data dir's `quickfix-review/` made read-only, a comment added in a repo → the comment is in the repo's review, and stderr has the table's warning once.
- [ ] (commit 1) concurrent: two headless Neovims adding a comment in different repos at the same time → both repos are in `roots.json`.
- [ ] (commit 2) `roots` prints the list: after the two-repos setup, `qfr.lua roots` → exit 0, stdout a JSON array of both entries sorted by `root`, nothing else on stdout; with no `roots.json`, `[]`.
- [ ] (commit 2) deleted review: one repo's `.quickfix-review/` deleted → `roots` leaves that entry out and exits 0, and `roots.json` is unchanged.

### Manual

- [ ] Remove the `register` call from `mutate` locally and run `scripts/test.sh test/test_cli.lua` → the two-repos test fails; restore it. Not a test because it needs a temporary edit to the code under test.

### Code review

After commit 2, `lua/quickfix-review/cli.lua` names roots.
```sh
grep -c "roots" lua/quickfix-review/cli.lua
```
→ 1+ lines

- The registry holds roots and dirs only: no comment, count or snapshot.
- No path writes `roots.json` outside the registry's lock.

## Other steps

- [ ] (commit 2) Docs: `README.md` and `doc/quickfix-review.txt` describe `roots.json` and the `roots` command.

## Do not

- Do not have the registry hold or cache comments. It would be stale as soon as a branch is switched.
- Do not print anything but the JSON array to stdout: tools parse it.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/location.lua` `resolve` and `stdpath_dir`: a git toplevel's default review is `<root>/.quickfix-review`, with `in_repo` set and `root` a realpath; outside git it is `stdpath('data')/quickfix-review/<basename>-<12 hex>`.

**E2.** `lua/quickfix-review/store/lock.lua` `with_lock(loc, fn)`: uses only `loc.lock` and `loc.flock`, waits up to a second for each, and returns true and `fn`'s results, or false and an error without running `fn`.

**E3.** `lua/quickfix-review/storage.lua` `atomic_write(path, str, tmp_dir)`: replaces `path` through a temp file and a rename, leaves `path` untouched on failure, and returns ok, err.

**E4.** `lua/quickfix-review/store.lua` `mutate`: runs `sync.mutate_at` with the location resolved once and pinned, and returns its result, which is nil for a change that was refused or failed. `add`, `restore`, `update`, `set_context`, `edit`, `respond`, `remove_if` and `clear` all change the review through it.

**E5.** `lua/quickfix-review/cli.lua` `main`: runs `export`, `clear` or `respond` when the argument count fits, and otherwise prints `USAGE` to stderr and returns 2; messages go to stderr, so stdout holds only the result.

**E6.** `scripts/adopt-stdpath.lua`: of the entries in `stdpath('data')/quickfix-review`, it considers only directories named `<name>-<12 hex>`.

**E7.** `test/test_cli.lua` `qfr` and `add`: each runs a child Neovim with `XDG_DATA_HOME` set to a temp dir.

### Lists

**E8.** `lua/quickfix-review/cli.lua` does not name roots.
```sh
grep -c "roots" lua/quickfix-review/cli.lua
```
→ prints `0`

**E9.** No file under lua or scripts names roots.json.
```sh
grep -rl "roots.json" lua scripts
```
→ 0 lines
