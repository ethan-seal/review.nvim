---
# quickfix-review-nvim-bccp
title: A torn lock pid file can name a live process
status: completed
type: bug
priority: normal
tags:
    - finding
created_at: 2026-11-20T18:32:02Z
updated_at: 2026-11-29T15:03:14Z
parent: quickfix-review-nvim-dl1m
---

**Claim: a lock pid file left holding only a prefix of its digits names a different pid [E2]; while a process with that pid lives, or belongs to another user, the mkdir lock is not broken and every write times out [E3][E4], a case the docs do not name [E5]. Whether a kill or a short write can leave such a file is the Question.**

**Found by:** planning quickfix-review-nvim-jd7b's fault model (any write may land torn), 2026-11-20. **If true:** a Neovim killed while taking the lock can block every later write to the review until the directory is removed; a prefix `1` names init, which never exits.

## Evidence

### Code

**E1.** `lua/review/store/lock.lua` `take`, the only writer of `<lockdir>/pid`:
1. `mkdir` of the lock directory;
2. `fs.open(<lockdir>/pid, 'w', 420)`, then one `fs.write(fd, '<pid>\n', 0)`; on `file.disk` these are `uv.fs_open` and `uv.fs_write`, one direct write(2) at offset 0 with no stdio buffer;
3. `fs.close`, which flushes nothing;
4. on a short `fs.write` it calls `fs.rmdir(lockdir)`, which fails on the non-empty directory since the pid file is not unlinked first, and returns `nil, 'could not write its pid'`, leaving the prefix behind;
5. returns `'lost'`, leaving the directory, when `read_pid` does not give its own pid.

**E2.** `lua/review/store/lock.lua` `read_pid` reads the raw bytes with `file.read` and returns `tonumber` of the part of `snap.data` before the first `\n`: a digit prefix reads as a smaller pid, all the digits without `\n` as the same pid, an empty file as no pid.

**E3.** `lua/review/store/lock.lua` `stale` breaks a lock with a pid only when it is this process's or the store's `pid_alive` is false (`lua/review/store/state.lua` defaults it to `log.pid_alive`); with no pid, once the directory is more than `STALE_SECONDS` (10) from now. `lua/review/log.lua` `pid_alive` counts every `kill(pid, 0)` error but `ESRCH` as alive.

**E4.** `lua/review/store/lock.lua` `with_lock` takes the flock, then `with_mkdir`, which waits up to `WAIT_MS` (1000) and returns `Timed out waiting for the lock`; a dead holder's flock is free, so the leftover directory decides.

**E5.** `docs/journal.md` documents the timeout only for a dead holder's pid reused by a live process.

## Question

Can a real kernel leave `<lockdir>/pid` holding a digit prefix when the writer is killed (SIGKILL, OOM) during that one `fs.write`? A short return (`ENOSPC`, `EDQUOT`) already leaves the prefix behind, per E1, with no kill; the open part is whether write(2) of a few bytes to a fresh regular file can be partial or cut off mid-write. Answer from the write(2) and signal semantics for regular files on Linux and macOS, with sources.

## Answer

**Yes on Linux, 2026-11-29.** A write(2) of a few bytes at offset 0 of an empty file can commit a prefix of them, and a SIGKILL can end the process right after. It needs a rare coincidence, but no unusual filesystem: it happens on ext4 as on tmpfs.

The bytes written are the Lua string's own memory: luv's `luv_prep_buf` (`src/misc.c`) hands `lua_tolstring`'s pointer to `uv_fs_write`, uncopied. A string of 7 or 8 bytes in the LuaJIT heap can straddle a page boundary. The path through Linux master (`mm/filemap.c`, `mm/shmem.c`, `fs/libfs.c`, `fs/buffer.c`, `fs/iomap/buffered-io.c`, `fs/ext4/inode.c`, `fs/btrfs/file.c`, `fs/nfs/file.c`, `mm/gup.c`, `arch/x86/mm/fault.c`, read 2026-11-29):

```text
take: fs.write(fd, "<pid>\n", 0) -> uv.fs_write -> pwrite(2)
└ generic_perform_write: one folio, since the bytes fit in one page
  ├ no prefault of the source: pos 0 is not past i_size 0
  ├ copy_folio_from_iter_atomic copies with page faults off, so it
  │ stops at a source page that is not resident: copied = k < len
  ├ ->write_end with copied = k
  │ ├ tmpfs, ramfs, NFS (shmem_write_end, simple_write_end,
  │ │ nfs_write_end): keep the k bytes, i_size = k
  │ └ ext4, XFS, btrfs (block_write_end, __iomap_write_end, btrfs's
  │   own check): drop a short copy into a folio that is not uptodate,
  │   and the loop retries with bytes = k, which copies whole: i_size = k
  ├ next pass: fatal_signal_pending -> break, if the SIGKILL is queued
  │ or else the tail's copy fails again and fault_in_readable pages it
  │ in; a fault taken in the kernel with a fatal signal pending fails
  │ (kernelmode_fixup_or_oops) -> -EFAULT -> break
  └ returns k; the process dies of its SIGKILL: <lockdir>/pid holds k
    digits, e.g. "1" from "12345\n", which names init
```

The coincidence: the string's tail page was reclaimed (swapped out) in the microseconds between building it and writing it, and a SIGKILL arrives before the tail is paged back in. Memory pressure brings both, since it is when the OOM killer acts. A page that cannot be read at all gives the same prefix with no kill, returned as a short count; `take` then leaves it behind [E1]. Whether `ENOSPC` or `EDQUOT` can also return short here was not checked; the Answer does not rest on it.

The kernel side was observed with a page made unreadable by `mprotect`, the stand-in for a tail page whose fault-in fails, on Linux 6.18.63:

| Bytes of `"12345\n"` before the unreadable page | ext4 (the repo) | tmpfs (`/dev/shm`) |
|---|---|---|
| 5 | returns 5, file holds `"12345"` | returns 5, file holds `"12345"` |
| 3 | returns 3, file holds `"123"` | returns 3, file holds `"123"` |
| 1 | returns 1, file holds `"1"` | returns 1, file holds `"1"` |

```ts
// K=<bytes before the unreadable page> bun torn-write.ts <dir>...
import { dlopen, FFIType, toArrayBuffer } from "bun:ffi";
const { symbols: c } = dlopen("libc.so.6", {
  mmap: { args: [FFIType.ptr, FFIType.u64, FFIType.i32, FFIType.i32, FFIType.i32, FFIType.i64], returns: FFIType.ptr },
  mprotect: { args: [FFIType.ptr, FFIType.u64, FFIType.i32], returns: FFIType.i32 },
  open: { args: [FFIType.cstring, FFIType.i32, FFIType.i32], returns: FFIType.i32 },
  pwrite: { args: [FFIType.i32, FFIType.ptr, FFIType.u64, FFIType.i64], returns: FFIType.i64 },
  close: { args: [FFIType.i32], returns: FFIType.i32 },
});
const PAGE = 4096, line = "12345\n", k = Number(process.env.K ?? 5);
const base = c.mmap(null, 2 * PAGE, 3, 0x22, -1, 0n)!; // RW, private anonymous
new Uint8Array(toArrayBuffer(base, 0, 2 * PAGE)).set(new TextEncoder().encode(line), PAGE - k);
c.mprotect(base + PAGE, PAGE, 0); // PROT_NONE
for (const dir of process.argv.slice(2)) {
  const path = `${dir}/torn-pid-${process.pid}`;
  const fd = c.open(Buffer.from(path + "\0"), 0o1101, 0o644); // O_WRONLY|O_CREAT|O_TRUNC
  const n = c.pwrite(fd, base + PAGE - k, BigInt(line.length), 0n);
  c.close(fd);
  console.log(`${dir}: pwrite returned ${n}, file holds ${JSON.stringify(await Bun.file(path).text())}`);
  await Bun.file(path).delete();
}
```

The documented semantics allow it on both systems: POSIX write() (Issue 8, pubs.opengroup.org, read 2026-11-29) says a write interrupted by a signal after it writes some data returns the number written; its atomicity rules (writes of up to `PIPE_BUF` to a pipe or FIFO; for a regular file, only that concurrent writes do not interleave) do not promise all or nothing. The Linux write(2) man page (man7.org) lists a signal among the causes of a short count. macOS follows POSIX, and its write(2) (xnu `bsd/man/man2/write.2`) has `EINTR` for a signal that interrupts the write before it completes. APFS is closed source and no Mac was at hand, so whether macOS can cut this write short was not observed; the fix below does not depend on it.

`docs/journal.md` does not name this timeout [E5]; the task, quickfix-review-nvim-w7n0, fixes it and adds it there.

## Then
- If yes: a task "Break a mkdir lock whose pid file has no final newline", in which `read_pid` itself, not only `stale`, treats data without a final `\n` as a missing pid (`break_lock`, `release` and `take` call it too, and `break_lock` bails when its re-read pid differs from the one judged), so the lock breaks once the directory, whose mtime moves when the pid file is created, is older than `STALE_SECONDS`; until then writes still time out.
- If no: scrap this bean, with the answer as the reason; jd7b's model then over-approximates the kernel and keeps the expectation.
