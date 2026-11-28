---
# quickfix-review-nvim-bccp
title: A torn lock pid file can name a live process
status: todo
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-20T18:32:02Z
updated_at: 2026-11-28T21:15:05Z
parent: quickfix-review-nvim-dl1m
---

**Claim: a lock pid file left holding only a prefix of its digits names a different pid [E2]; while a process with that pid lives, or belongs to another user, the mkdir lock is not broken and every write times out [E3][E4], a case the docs do not name [E5]. Whether a kill or a short write can leave such a file is the Question.**

**Found by:** planning quickfix-review-nvim-jd7b's fault model (any write may land torn), 2026-11-20. **If true:** a Neovim killed while taking the lock can block every later write to the review until the directory is removed; a prefix `1` names init, which never exits.

## Evidence

### Code

**E1.** `lua/quickfix-review/store/lock.lua` `take`, the only writer of `<lockdir>/pid`:
1. `mkdir` of the lock directory;
2. `fs.open(<lockdir>/pid, 'w', 420)`, then one `fs.write(fd, '<pid>\n', 0)`; on `file.disk` these are `uv.fs_open` and `uv.fs_write`, one direct write(2) at offset 0 with no stdio buffer;
3. `fs.close`, which flushes nothing;
4. on a short `fs.write` it calls `fs.rmdir(lockdir)`, which fails on the non-empty directory since the pid file is not unlinked first, and returns `nil, 'could not write its pid'`, leaving the prefix behind;
5. returns `'lost'`, leaving the directory, when `read_pid` does not give its own pid.

**E2.** `lua/quickfix-review/store/lock.lua` `read_pid` reads the raw bytes with `file.read` and returns `tonumber` of the part of `snap.data` before the first `\n`: a digit prefix reads as a smaller pid, all the digits without `\n` as the same pid, an empty file as no pid.

**E3.** `lua/quickfix-review/store/lock.lua` `stale` breaks a lock with a pid only when it is this process's or `log.pid_alive` is false; with no pid, once the directory is older than `STALE_SECONDS` (10). `lua/quickfix-review/log.lua` `pid_alive` counts every `kill(pid, 0)` error but `ESRCH` as alive.

**E4.** `lua/quickfix-review/store/lock.lua` `with_lock` takes the flock, then `with_mkdir`, which waits up to `WAIT_MS` (1000) and returns `Timed out waiting for the lock`; a dead holder's flock is free, so the leftover directory decides.

**E5.** `docs/journal.md` documents the timeout only for a dead holder's pid reused by a live process.

## Question

Can a real kernel leave `<lockdir>/pid` holding a digit prefix when the writer is killed (SIGKILL, OOM) during that one `fs.write`? A short return (`ENOSPC`, `EDQUOT`) already leaves the prefix behind, per E1, with no kill; the open part is whether write(2) of a few bytes to a fresh regular file can be partial or cut off mid-write. Answer from the write(2) and signal semantics for regular files on Linux and macOS, with sources.

## Answer

## Then
- If yes: a task "Break a mkdir lock whose pid file has no final newline", in which `read_pid` itself, not only `stale`, treats data without a final `\n` as a missing pid (`break_lock`, `release` and `take` call it too, and `break_lock` bails when its re-read pid differs from the one judged), so the lock breaks once the directory, whose mtime moves when the pid file is created, is older than `STALE_SECONDS`; until then writes still time out.
- If no: scrap this bean, with the answer as the reason; jd7b's model then over-approximates the kernel and keeps the expectation.
