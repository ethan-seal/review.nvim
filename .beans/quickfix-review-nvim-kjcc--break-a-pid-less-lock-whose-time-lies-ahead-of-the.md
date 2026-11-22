---
# quickfix-review-nvim-kjcc
title: Break a pid-less lock whose time lies ahead of the clock
status: todo
type: bug
priority: normal
created_at: 2026-11-22T21:45:59Z
updated_at: 2026-11-22T22:14:34Z
parent: quickfix-review-nvim-dl1m
---

## Review

**Symptom**: After a Neovim crashes while taking the review's lock and the system clock is then set back, adds fail with `quickfix-review: Timed out waiting for the lock <path>` until the clock catches up.

**Decision: A lock left by a Neovim that crashed taking it is cleared once taken more than 10 s before or after the current time.**

- Clock correction: a wall clock set back makes that lock look taken in the future, so today it is never cleared.
- Nothing else changes: a lock held by a running Neovim is still never cleared, and a lock from a Neovim that crashed taking it under 10 s ago still makes the add time out.

| Situation | What you'll see |
|---|---|
| A Neovim crashed taking the lock, then the clock was set back more than 10 s | The next add succeeds. |
| A Neovim crashed taking the lock under 10 s ago | As today: `quickfix-review: Timed out waiting for the lock <path>`, until it is more than 10 s away. |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the simulated clock steps, quickfix-review-nvim-ypnq.

**My choices, unconfirmed:** the same 10 s whether the clock was set back or the lock is old.

**Root cause**: `stale` judges a lock with no pid by `time() - mtime.sec > STALE_SECONDS` [E1]. `time()` is the wall clock and the wait's deadline is on `hrtime` [E5], so once the clock is set back past the lock's mtime, each attempt waits its 1 s and fails [E2][E3] until the clock passes mtime + 10 s:

```text
12:00:00  Neovim A: mkdir lock, killed before writing its pid   (mtime 12:00:00)
          clock corrected back to 11:00:00
11:00:05  Neovim B add: stale? 11:00:05 - 12:00:00 = -3595 s, not > 10 -> wait 1 s -> timed out
          ...every add until 12:00:11
```

**Reproduction**: in `test/test_lock.lua`, make the lock directory with no pid file, set its mtime an hour ahead with `uv.fs_utime` [E4], then call `lock.with_lock`: it returns false and `Timed out waiting for the lock <loc.lock>`, its function never run.

**Expected**: the function runs and the old lock directory is gone.

## The edit

### Commit 1: Break a pid-less lock whose time is far from now

`stale`'s rule for a lock with no pid becomes `math.abs(time() - mtime.sec) > STALE_SECONDS`; the comment above it says why a time ahead counts. Every other rule of `stale` stays.

## Verify

### Tests

```sh
scripts/test.sh test/test_lock.lua
```

→ exit 0

```sh
scripts/test.sh
```

→ exit 0

- [ ] (commit 1) A lock with no pid, its mtime an hour ahead → `with_lock` runs its function at once and the directory is gone.
- [ ] (commit 1) A lock with no pid, its mtime 5 s ahead → `with_lock` returns `Timed out waiting for the lock <loc.lock>`, as for one 5 s old.

### Manual

- [ ] (commit 1) Revert the rule. The hour-ahead test fails with the timeout.

## Do not

- Do not treat any time ahead as stale: a holder between its mkdir and its pid write, after a small step back, would have its lock broken under it.

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/lock.lua` `stale`: with no pid, stale when the store's `time()` minus the lock directory's `mtime.sec` exceeds `STALE_SECONDS` (10).

**E2.** `lua/quickfix-review/store/lock.lua` `with_mkdir` retries a lock that is not stale until a deadline `WAIT_MS` (1000) ahead on `hrtime`, then returns `Timed out waiting for the lock <path>`; `with_lock` takes it inside the flock, which a crashed holder's kernel released, and passes that error out unchanged.

**E3.** `lua/quickfix-review/store.lua` `add` runs through `sync.mutate_at`, which reports a change the lock refused as `quickfix-review: <error>`; `journal.locked` passes the lock's error through unchanged.

**E4.** `test/test_lock.lua` sets an old lock directory's mtime with `uv.fs_utime`.

**E5.** `lua/quickfix-review/store/state.lua`: the default store's `time` is `os.time()`, its `hrtime` `uv.hrtime()`.
