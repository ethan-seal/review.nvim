---
# quickfix-review-nvim-f4bv
title: Read journal files through one snapshot read that is whole or an error
status: completed
type: task
priority: normal
created_at: 2026-11-15T03:59:00Z
updated_at: 2026-11-17T00:39:59Z
parent: quickfix-review-nvim-xeal
---

## Review

**Symptom**: Rarely, comments in a review file are missing with no error: when the file can be opened but not stat'd, or the operating system returns fewer bytes than asked.

**Decision: A read of a review file returns everything it asked for, or fails with an error.**
- A failed stat or a short read no longer passes for the file's end.
- You see a refusal where comments went missing; reads that succeed today are unchanged.
- First of five refactors of the journal's reading. Nothing else changes.

| Situation | What you'll see |
|---|---|
| a segment can be opened but not stat'd | the review is refused: `Could not stat <path>` |
| a read comes back short (a network filesystem, a signal) and the file holds the rest | the rest is read, and every comment is shown |
| the file ends before the size it reported | the review is refused: `Could not read <path>: short read` |

**Breaks or can't be undone:** nothing

**Not in this bean:** checking a checkpoint with one read per file (quickfix-review-nvim-ghjn); the sync and load built on this read (quickfix-review-nvim-giyp, quickfix-review-nvim-1cz5).

**My choices, unconfirmed:** the message `Could not read <path>: short read`.

**Root cause**: A read from the start of a segment whose fstat fails takes its size as 0 and succeeds with no events [E1]. Each read makes one `fs_read` and takes what it returns as the rest of the file [E2]; when the next segment exists, a sync then moves on to it, so lines a short read left are skipped until the next load [E3]. Five places open a journal file for reading, each with its own failure rules [E4].

**Reproduction**: in a test, write a segment with a header and one comment, make `vim.uv.fs_fstat` return nil, call `log.read(path)` → 0 events and no error.

**Expected**: nil and `Could not stat <path>`.

## The edit

### Commit 1: Add file.read and a pure log.parse

A snapshot read: the bytes of a range of a file with the stat of the fd they came from, whole or an error. New `lua/quickfix-review/file.lua`, beside `log.lua` and requiring only `vim.uv`, because `log.lua` must not require a store module.

- `file.read(path, from, upto)` → `snap = { data, from, stat, id }`, or `nil, err, code`. `from` defaults to 0; `upto` defaults to the file's size and is clamped to it. `stat` is the fstat of the fd, taken before any byte is read. `code` is the libuv error name when the OS gave one (`ENOENT`); quickfix-review-nvim-ghjn branches on it.
- `file.id(stat)` → the stat identity as one string, compared with `==`: device, inode, size, and mtime and ctime to the nanosecond; nil for nil. `snap.id` is `file.id(snap.stat)`.
- `#data` is exactly the clamped range: a short `fs_read` is continued from where it stopped, and end of file before then is an error. An empty range reads nothing and returns `''`.
- Messages: `Could not read <path>: <err>` (open or read fails), `Could not stat <path>`, `<path> is shorter than what was read of it` (`from` past the end), `Could not read <path>: short read`.
- `log.parse(data, from, lines, seen, where)` is today's `log.read` after its read, with no IO: the same result and messages, `where` in place of the path. `log.header_of(data)` is the same for `log.read_header`.

Nothing calls them yet.

### Commit 2: Read the journal's files through file.read

`log.read`, `log.read_header` and `segment.read_fd` keep their signatures and returns; each becomes `file.read`, then the pure function. `log.read`'s `ino` comes from `snap.stat`; `log.read_header` reads at most 4096 bytes and still answers nil on any error.

Untouched: `log.append` (a writer), `log.at_line_start` and `tail_at` in `lua/quickfix-review/store/journal.lua` (later beans remove them), `location.read_bytes`, `track.lua`.

## Verify

### Tests

`file.read` and the parsers.
```sh
scripts/test.sh test/test_log.lua
```
→ exit 0

The whole suite.
```sh
scripts/test.sh
```
→ exit 0

In `test/test_log.lua`. The fstat and short-read tests wrap `vim.uv.fs_fstat` and `vim.uv.fs_read` and restore them after.

- [ ] (commit 1) parse matches read: for each fixture already in `test/test_log.lua`, `log.parse` of the file's bytes → the same events, offset, lines, header and warnings as `log.read`
- [ ] (commit 1) a range is read whole: a 10-byte file, `file.read(p, 3, 7)` → bytes 3..6, `stat.ino` the file's inode, `id == file.id(uv.fs_stat(p))`
- [ ] (commit 1) a short read is continued: `fs_read` returns half the bytes once → the whole range
- [ ] (commit 1) a read that cannot be whole is refused: a missing file → code `ENOENT`; `from` past the end → `is shorter than what was read of it`; `fs_fstat` failing → `Could not stat`; `fs_read` returning half and then `''` → `short read`
- [ ] (commit 2) a failed stat refuses the segment: `fs_fstat` failing, `log.read(path)` → nil and `Could not stat <path>`
- [ ] (commit 2) a short read loses nothing: `fs_read` returns half once → `log.read` gives every event, and `segment.read_fd` every byte

### Manual

- [ ] (commit 2) The failed-stat test fails on broken code: make `file.read` return `data = ''` when the fstat fails, run `scripts/test.sh test/test_log.lua` → that test fails; undo. Done by hand because it checks the test, not the code.

### Code review

The only direct reads left in `lua/quickfix-review/log.lua` are append's and at_line_start's, and `lua/quickfix-review/store/segment.lua` has none.
```sh
grep -c "uv.fs_read" lua/quickfix-review/log.lua lua/quickfix-review/store/segment.lua
```
```expect
lua/quickfix-review/log.lua:2
lua/quickfix-review/store/segment.lua:0
```

- `file.read` never returns data shorter than its range, and closes the fd on every path.

## Do not

- Do not let `file.read` return what it read so far with an error, or data without a stat: every later bean's argument rests on "complete, and from this fd".
- Do not change `log.read`'s other messages: tests and the refusal shown to the user quote them.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/log.lua` read takes the size as 0 when `fs_fstat` fails, so from offset 0 it returns success with no events and `ino = nil`.

**E2.** `lua/quickfix-review/log.lua` read and `lua/quickfix-review/store/segment.lua` read_fd each make one `fs_read` and use what it returns as the rest of the file.

**E3.** `lua/quickfix-review/store/journal.lua` read_tail, when the next segment exists, reads the current segment once from its offset and then moves to the next segment, whatever length that read returned.

### Lists

**E4.** Five `uv.fs_open(path, 'r'` calls open a journal file for reading: three in `lua/quickfix-review/log.lua`, one in `lua/quickfix-review/store/segment.lua`, one in `lua/quickfix-review/store/journal.lua`.
```sh
grep -c "uv.fs_open(path, 'r'" lua/quickfix-review/log.lua lua/quickfix-review/store/segment.lua lua/quickfix-review/store/journal.lua
```
```expect
lua/quickfix-review/log.lua:3
lua/quickfix-review/store/segment.lua:1
lua/quickfix-review/store/journal.lua:1
```
