---
# quickfix-review-nvim-bccp
title: A torn lock pid file can name a live process
status: todo
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-20T18:32:02Z
updated_at: 2026-11-28T03:44:57Z
---

**Claim: a lock pid file left holding only a prefix of its digits names a different pid [E1][E2]; while a process with that pid lives, or belongs to another user, the mkdir lock is not broken and every write times out [E3][E4], a case the docs do not name [E5]. Whether a kill or a failed flush can leave such a file is the Question.**

**Found by:** planning quickfix-review-nvim-jd7b's fault model (any write may land torn), 2026-11-20. **If true:** a Neovim killed while taking the lock can block every later write to the review until the directory is removed; a prefix `1` names init, which never exits.

## Evidence

### Code

**E1.** `lua/quickfix-review/store/lock.lua` `take`, the only writer of `<lockdir>/pid`:
1. `mkdir` of the lock directory;
2. `io.open(<lockdir>/pid, 'w')`, then one `fh:write` of `<pid>\n` into the stdio buffer;
3. `fh:close()`, whose flush issues the one `write(2)` and whose result is ignored;
4. returns `'lost'`, leaving the directory, when `read_pid` does not give its own pid.

**E2.** `lua/quickfix-review/store/lock.lua` `read_pid` returns `tonumber` of the first line, read with `'*l'`, which strips the `\n`: a digit prefix reads as a smaller pid, all the digits without `\n` as the same pid, an empty file as no pid.

**E3.** `lua/quickfix-review/store/lock.lua` `stale` breaks a lock with a pid only when it is this process's or `log.pid_alive` is false; with no pid, once the directory is older than `STALE_SECONDS` (10). `lua/quickfix-review/log.lua` `pid_alive` counts every `kill(pid, 0)` error but `ESRCH` as alive.

**E4.** `lua/quickfix-review/store/lock.lua` `with_lock` takes the flock, then `with_mkdir`, which waits up to `WAIT_MS` (1000) and returns `Timed out waiting for the lock`; a dead holder's flock is free, so the leftover directory decides.

**E5.** `docs/journal.md` documents the timeout only for a dead holder's pid reused by a live process.

## Question

Can a real kernel leave `<lockdir>/pid` holding a digit prefix when the writer is killed (SIGKILL, OOM) during the flush at `fh:close()`, or when that flush is short (`ENOSPC`, `EDQUOT`)? Answer from the write(2) and signal semantics for regular files on Linux and macOS, with sources.

## Answer

## Then
- If yes: a task "Break a mkdir lock whose pid file has no final newline", which reads the raw bytes (`'*l'` hides the `\n`) and treats a pid without `\n` like a missing pid, so the lock breaks once it is older than `STALE_SECONDS`; until then writes still time out.
- If no: scrap this bean, with the answer as the reason; jd7b's model then over-approximates the kernel and keeps the expectation.
