---
# quickfix-review-nvim-y8pj
title: Route journal writes and lock files through the filesystem interface
status: todo
type: feature
priority: normal
created_at: 2026-11-19T21:09:00Z
updated_at: 2026-11-22T01:32:06Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-xqhy
---

## Review

**Decision: Let tests stand in for every file the plugin touches when it saves comments or opens a review.**

- An internal change to how the plugin reaches its files: you see no change.
- Saving comments, starting a new review file when the current one fills up, creating the review's directories and taking its lock reach the same files on disk as today.
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| You add or save comments, alone or with another Neovim on the review, a review file fills up and a new one starts, or you restart Neovim and reopen the review | The same comments, files and messages as today. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the journal reader's reads, quickfix-review-nvim-xqhy; per-store clock, entropy, process identity and lock ownership, quickfix-review-nvim-4g2z; the simulated filesystem, quickfix-review-nvim-wpiv; a simulated flock and two writers in the simulator, quickfix-review-nvim-y4uh; snapshot GC's own file operations, not planned.

**My choices, unconfirmed:** none.

**Background.** The journal now loads from segment 1 after quickfix-review-nvim-njq9. `log.append` and the `segment` writers call `uv.fs_*` directly [E1][E2][E5], and `lua/quickfix-review/store/segment.lua` and `location.lua` also reach the disk through `io.open`, `os.remove` and `vim.fn` [E4]. `lua/quickfix-review/store/lock.lua` uses `uv.fs_*`, `io.open`, `os.remove` and `ffi.C.flock` [E6].

## The edit

### Commit 1: Route journal writes through the fs

Extend the fs from quickfix-review-nvim-xqhy (default `file.disk`) with `write`, `fsync`, `link`, `rename`, `unlink`, `mkdirp` and `list`; a directory fsync opens it with the fs's `open`. Route through it every file operation of `log.append`, `log.read_header`, `segment` (`list`, `fsync_dir`, `durable_write`, `create`, `write_refs`), `segment.observer`, the `journal` stats, `journal.locked`'s directory creation and markers, `location.read_bytes`, `location.has_review` and the `location` directory checks and creation [E1][E2][E4][E5].

- The fs argument is optional and defaults to `file.disk`: `migrate`, `adopt`, `maintenance` and the tests can use the default.
- `list` returns bare names, as `uv.fs_scandir` does.
- Framing, partial-write counting and whole-segment publication stay in production Lua [E1][E2]. The lock's own files are commit 2's.

### Commit 2: Take the lock's files through the fs

The production lock reaches every file it touches through an fs, the one `journal.locked` was given, default `file.disk` [E6].

- The fs gains `flock(fd, op)` (true, or false and the errno), `mkdir` and `rmdir` (as `uv.fs_mkdir` and `uv.fs_rmdir` return). `file.disk`'s `flock` calls `ffi.C.flock` and reads `ffi.errno()` before returning [E3].
- The lock's other file calls use the fs's `open`, `read`, `write`, `close`, `stat`, `rename` and `unlink` [E6].
- The lock's logic, its `backend` choice and `test/test_lock.lua` stay unchanged.

## Verify

### Tests

```sh
scripts/test.sh test/test_log.lua test/test_sealing.lua test/test_sync.lua test/test_lock.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) Generated adds, seals and restarts through a path-remapping fs onto a directory the default paths do not name; the test creates the unmapped directory for the lock files alone → the same comments and segments as the default fs, and the unmapped directory holds nothing but the lock files.
- [ ] (commit 1) The existing suite, unchanged → still passes.
- [ ] (commit 2) The path-remapping test, now without the unmapped directory → the same results, and nothing is created outside the mapped directory.
- [ ] (commit 2) `test/test_lock.lua`, unchanged → still passes.

### Manual

- [ ] Temporarily bypass the fs in `log.append`. The path-remapping test fails to find the segment at the unmapped path. Restore it.

### Code review

- The real writer still counts partially landed events and publishes each new segment whole.

The lock makes no file call of its own (commit 2):
```sh
rg -n "uv\.fs_|io\.open|os\.remove|ffi\.C\.flock" lua/quickfix-review/store/lock.lua
```
→ exit 1

## Do not

- Do not leave a file call on the journal's path outside the fs (`io.open`, `os.remove`, `vim.fn.mkdir`/`isdirectory`, or a bare `uv.fs_*`): the simulator never sees that read, write, deletion or directory [E4][E5].
- Do not read `ffi.errno()` anywhere but right after `ffi.C.flock` in `file.disk`'s `flock`: a call in between can overwrite it, and a contended flock then reads as unsupported, so the review drops to the mkdir lock for the session [E3].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/log.lua` `append` frames events as JSON lines, prefixed by `\n` when the file's last byte is not one; it opens, fstats, reads, writes, fsyncs and closes the segment with `uv.fs_*`, and on a short `uv.fs_write` counts the events whose newline was written.

**E2.** `lua/quickfix-review/store/segment.lua` `durable_write` removes any old temp with `os.remove`, writes it through `write_new`, renames it into place with `uv.fs_rename` and fsyncs the directory; `create` publishes a new segment by hard-linking a temp file to its name.

**E3.** `lua/quickfix-review/store/lock.lua` `with_flock` reads `ffi.errno()` right after a failed `ffi.C.flock`, retries only `EAGAIN` and `EINTR`, and returns any other errno as unsupported, which `with_lock` remembers for the session (except `ENOLCK`) and answers with the mkdir lock alone.

### Lists

**E4.** `lua/quickfix-review/store/segment.lua`, `lua/quickfix-review/store/checkpoint.lua` and `lua/quickfix-review/store/location.lua` call `io.open`, `os.remove`, `vim.fn.mkdir` or `vim.fn.isdirectory` on exactly these many lines.
```sh
grep -cE 'io\.open|os\.remove|vim\.fn\.(mkdir|isdirectory)' lua/quickfix-review/store/segment.lua lua/quickfix-review/store/location.lua
```
```expect
lua/quickfix-review/store/segment.lua:12
lua/quickfix-review/store/location.lua:10
```

**E5.** `lua/quickfix-review/log.lua`, `lua/quickfix-review/store/segment.lua`, `lua/quickfix-review/store/journal.lua` and `lua/quickfix-review/store/location.lua` call `uv.fs_*` on exactly these many lines.
```sh
grep -c 'uv\.fs_' lua/quickfix-review/log.lua lua/quickfix-review/store/segment.lua \
  lua/quickfix-review/store/journal.lua lua/quickfix-review/store/location.lua
```
```expect
lua/quickfix-review/log.lua:7
lua/quickfix-review/store/segment.lua:12
lua/quickfix-review/store/journal.lua:3
lua/quickfix-review/store/location.lua:1
```

**E6.** `lua/quickfix-review/store/lock.lua` reaches files through exactly these calls.
```sh
grep -oE "uv\.fs_[a-z]+|io\.open|os\.remove|ffi\.C\.flock" lua/quickfix-review/store/lock.lua | sort -u
```
```expect
ffi.C.flock
io.open
os.remove
uv.fs_close
uv.fs_mkdir
uv.fs_open
uv.fs_rename
uv.fs_rmdir
uv.fs_stat
```
