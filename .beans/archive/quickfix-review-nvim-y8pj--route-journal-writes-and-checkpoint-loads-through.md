---
# quickfix-review-nvim-y8pj
title: Route journal writes and lock files through the filesystem interface
status: completed
type: feature
priority: normal
created_at: 2026-11-19T21:09:00Z
updated_at: 2026-11-22T16:30:58Z
parent: quickfix-review-nvim-lmmg
blocked_by:
    - quickfix-review-nvim-xqhy
---

## Review

**Decision: Let tests stand in for every file the plugin touches when it saves comments or opens a review.**

- An internal change to how the plugin reaches its files: you see no change.
- Saving comments, starting a new review file when the current one fills up, creating the review's directories and the check that stops two Neovims from saving the review at the same moment reach the same files on disk as today.
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| You add or save comments, alone or with another Neovim on the review, a review file fills up and a new one starts, or you restart Neovim and reopen the review | The same comments, files and messages as today. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the journal reader's reads, quickfix-review-nvim-xqhy; per-store clock, entropy, process identity and lock ownership, quickfix-review-nvim-4g2z; the simulated filesystem, quickfix-review-nvim-wpiv; a simulated flock and two writers in the simulator, quickfix-review-nvim-y4uh; snapshot files' own operations, not planned.

**My choices, unconfirmed:** none.

**Background.** The journal now loads from segment 1 after quickfix-review-nvim-njq9. `log.append` and the `segment` writers call `uv.fs_*` directly [E1][E2][E7], and `lua/quickfix-review/store/segment.lua` and `location.lua` also reach the disk through `io.open`, `os.remove` and `vim.fn` [E6]. `lua/quickfix-review/store/lock.lua` uses `uv.fs_*`, `io.open`, `os.remove` and `ffi.C.flock` [E8].

## The edit

### Commit 1: Route journal writes through the fs

Extend the fs from quickfix-review-nvim-xqhy (default `file.disk`) with `write`, `fsync`, `link`, `unlink`, `mkdirp` and `list`; each takes and returns what its `uv.fs_*` namesake does, as xqhy's do. A directory fsync opens it with the fs's `open`; a directory check is a `stat` of its type. Route through it every file operation of `log.append`, `segment` (`list`, `fsync_dir`, `create`, `create_file`), the `journal` stats, `journal.locked`'s directory creation and markers, `location.read_bytes`, `location.has_review` and the `location` directory checks and creation [E1][E2][E6][E7]. `log.read_header` reads only through `file.read` [E5], so it passes its fs there.

- The fs argument is optional and defaults to `file.disk`: `migrate`, `adopt`, `maintenance` and the tests can use the default.
- `list` returns bare names, as `uv.fs_scandir` does.
- Framing, partial-write counting and whole-segment publication stay in production Lua [E1][E2]. The lock's own files are commit 2's.

### Commit 2: Take the lock's files through the fs

The production lock reaches every file it touches through an fs, default `file.disk` [E8]. `journal.locked` takes an optional fs and passes it to `lock.with_lock`, which takes it as an optional last argument; `adopt`'s direct `lock.with_lock` call inside `journal.locked` keeps the default.

- The fs gains `flock(fd, op)` (true, or false and the errno), `mkdir`, `rmdir` and `rename` (as `uv.fs_mkdir`, `uv.fs_rmdir` and `uv.fs_rename` return). `file.disk`'s `flock` requires `ffi` at each call, calls `ffi.C.flock` and reads `ffi.errno()` before returning [E3], so `test/test_lock.lua`'s fake `ffi` still reaches it [E4].
- The lock's other file calls use the fs's `open`, `read`, `write`, `close`, `stat`, `rename` and `unlink` [E8].
- The lock's logic and its `backend` choice stay unchanged. In `test/test_lock.lua`, only the test that moves the lock away at the pid write changes: it hooks the fs's `open` instead of `io.open` [E4].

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
- [ ] (commit 2) `test/test_lock.lua`, with only the pid-write test's hook moved onto the fs → passes.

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

- Do not leave a file call on the journal's path outside the fs (`io.open`, `os.remove`, `vim.fn.mkdir`/`isdirectory`, or a bare `uv.fs_*`): the simulator never sees that read, write, deletion or directory [E6][E7].
- Do not read `ffi.errno()` anywhere but right after `ffi.C.flock` in `file.disk`'s `flock`: a call in between can overwrite it, and a contended flock then reads as unsupported, so the review drops to the mkdir lock for the session [E3].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/log.lua` `append` frames events as JSON lines, prefixed by `\n` when the file's last byte is not one; it opens, fstats, reads, writes, fsyncs and closes the segment with `uv.fs_*`, and on a short `uv.fs_write` counts the events whose newline was written.

**E2.** `lua/quickfix-review/store/segment.lua` `create_file` removes any old temp with `os.remove`, writes it through `write_new`, hard-links it to its name with `uv.fs_link`, removes the temp and fsyncs the directory; `create` publishes a new segment through `create_file`, and `lua/quickfix-review/store/location.lua` `seed` writes the review's markers through it.

**E3.** `lua/quickfix-review/store/lock.lua` `with_flock` reads `ffi.errno()` right after a failed `ffi.C.flock`, retries only `EAGAIN` and `EINTR`, and returns any other errno as unsupported, which `with_lock` remembers for the session (except `ENOLCK`) and answers with the mkdir lock alone.

**E4.** `test/test_lock.lua`: the errno tests install a fake `ffi` through `package.preload` and reload only `lock.lua`; "a lock moved away by a breaker before its pid is written is taken again" replaces the global `io.open` to move the lock directory at the pid file's open; the stale-break test replaces `uv.fs_rename`.

**E5.** `lua/quickfix-review/log.lua` `read_header` reaches the disk only through `file.read`.

### Lists

**E6.** `lua/quickfix-review/store/segment.lua` and `lua/quickfix-review/store/location.lua` call `io.open`, `os.remove`, `vim.fn.mkdir` or `vim.fn.isdirectory` on exactly these many lines.
```sh
grep -cE 'io\.open|os\.remove|vim\.fn\.(mkdir|isdirectory)' lua/quickfix-review/store/segment.lua lua/quickfix-review/store/location.lua
```
```expect
lua/quickfix-review/store/segment.lua:7
lua/quickfix-review/store/location.lua:10
```

**E7.** `lua/quickfix-review/log.lua`, `lua/quickfix-review/store/segment.lua` and `lua/quickfix-review/store/journal.lua` call `uv.fs_*` on exactly these many lines.
```sh
grep -c 'uv\.fs_' lua/quickfix-review/log.lua lua/quickfix-review/store/segment.lua \
  lua/quickfix-review/store/journal.lua
```
```expect
lua/quickfix-review/log.lua:7
lua/quickfix-review/store/segment.lua:11
lua/quickfix-review/store/journal.lua:3
```

**E8.** `lua/quickfix-review/store/lock.lua` reaches files through exactly these calls.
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
