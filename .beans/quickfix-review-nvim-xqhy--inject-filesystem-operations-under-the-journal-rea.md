---
# quickfix-review-nvim-xqhy
title: Inject filesystem operations under the journal reader
status: todo
type: feature
priority: normal
created_at: 2026-11-18T17:40:07Z
updated_at: 2026-11-22T00:33:08Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-njq9
---

## Review

**Decision: Let tests stand in for file access when the plugin loads saved review comments.**

- A change to how the plugin's tests work: you see no change.
- Loading comments, picking up comments another Neovim saved, the error messages you are shown and recovery after a failed load all stay the same.
- Normal use reads files from disk exactly as it does now. Only loading comments can be faked in tests; saving comments still goes straight to the files on disk.

| Situation | What you'll see |
|---|---|
| You open a review, or another Neovim saves comments to it | The same comments and error messages as today. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the simulated filesystem and seeded scheduler (quickfix-review-nvim-wpiv); write, fsync, link, rename, unlink, mkdirp and list (quickfix-review-nvim-y8pj).

**My choices, unconfirmed:** none.

**Terms:** **fs**: a table of the file operations the journal reader makes, `stat`, `open`, `fstat`, `read`, `close`, each taking and returning what the `vim.uv.fs_*` function of the same name does. The simulated filesystem of quickfix-review-nvim-wpiv is another fs. Code: the `fs` argument; `file.disk` (new) is the default one.

**Background.** `lua/quickfix-review/file.lua` `read` takes one snapshot of a file through one fd [E1]; `stat_id` stats by path. `lua/quickfix-review/store/reader.lua` reads through both, and acts on the error codes of `file.read` [E2]. This work starts after quickfix-review-nvim-njq9 removes the checkpoint start position and `reader.prefix`.

## The edit

### Commit 1: Pin the read error codes the reader acts on

Tests only, green on the current code: the `ESHORT` code of a read from past the end, and a successor segment that is missing against one that cannot be read, before any move [E2].

### Commit 2: Read the journal through an injected fs

`file.disk` is the default fs. Like `file.lua` today [E3], its functions look up `vim.uv.fs_*` at each call, so tests that swap a `vim.uv` field keep working [E4].

- `file.read(path, from, upto, fs)` and `file.stat_id(path, fs)` take an optional last fs, default `file.disk`; `read_range` takes it too. Closing, range clamping, short-read retry and the error messages and codes stay in `file.read`.
- `reader.new(events, journal_id, sink, seen, fs)` stores the fs in the reader. All reader reads and stats pass it, including stat checks of sealed segments.
- An fd is opaque: `file.read` only hands it back to the same fs.
- Other callers use the disk default until quickfix-review-nvim-y8pj routes the remaining journal operations through the fs.

## Verify

### Tests

```sh
scripts/test.sh test/test_log.lua test/test_reader.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) A read from past the end → nil, the existing message and code `ESHORT`.
- [ ] (commit 1) A missing next segment → the sync reads the rest of the current one and succeeds; a next segment whose open fails with `EIO`, before any move → `reader.read` returns nil and that error.
- [ ] (commit 2) Reader bound to a path-remapping fs: the journal's directory does not exist, and the fs maps it onto a generated history on disk of at least two segments. Starting and reading through a move-on gives the same events, positions and sealed identities as the default reader on that directory. A read that skips the fs finds nothing: stale or an error, or for the next segment fewer events.
- [ ] (commit 2) The existing suite, including the tests that swap `file.read` or a `vim.uv` field → still pass.

### Manual

- [ ] Temporarily drop the fs from the reader's successor read. The path-remapping test fails to move to the next segment. Restore it.

### Code review

- No call in `reader.lua` reads or stats a file without the reader's fs.
- `file.read` keeps one fd for its stat and its bytes.

## Do not

- Do not copy the `vim.uv` functions into `file.disk` when the module loads: the tests that inject a short read and expect success would pass without running the retry [E4].
- Do not leave the two `file.read` wrappers that forward only `path, from, upto` as they are: they drop the fs. Forward all arguments [E5].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/file.lua` `read`, in order:
1. `fs_open` the path; on failure returns the message and the libuv code.
2. `fs_fstat` the fd; on failure closes it and returns a message with no code.
3. A `from` past the size closes it and returns code `ESHORT`.
4. Clamps `upto` to the size and reads the range, continuing a short `fs_read`; an empty chunk is an error with no code.
5. Closes the fd and returns `{ data, from, stat, id }`.

**E2.** `lua/quickfix-review/store/reader.lua` acts on codes: `M.new` returns stale on `ENOENT` of segment 1; `rest_step` returns stale on `ENOENT` or `ESHORT`; `look` falls back to `rest_step` on `ENOENT` of the next segment and returns any other error, which `M.read` returns before any move and turns stale after one.

**E3.** `lua/quickfix-review/file.lua` keeps the `vim.uv` table and looks each `fs_*` function up on it when it calls it.

**E4.** `test/test_log.lua` `with_uv` replaces a `vim.uv` field, including `fs_read` with a short read the test expects to succeed; `test/test_sync.lua` counts `vim.uv.fs_open` calls during a sync.

### Lists

**E5.** In `test/test_reader.lua` and `test/test_sealing.lua`, exactly two wrappers of `file.read` forward only `path, from, upto`.
```sh
grep -c 'file.read = function(path, from, upto)' test/test_reader.lua test/test_sealing.lua
```
```expect
test/test_reader.lua:1
test/test_sealing.lua:1
```
