---
# quickfix-review-nvim-cw9s
title: Retry, then report, a lock pid file a Neovim cannot read of its own lock
status: completed
type: bug
priority: normal
created_at: 2026-11-29T16:50:07Z
updated_at: 2026-11-29T18:32:53Z
parent: quickfix-review-nvim-dl1m
blocked_by:
    - quickfix-review-nvim-w7n0
---

## Review

**Symptom**: After a Neovim cannot read the review's lock file (too many open files, say) as a change finishes saving, other Neovims' adds fail with `review: Timed out waiting for the lock <path>` until it is closed; nothing says why.

**Decision: A Neovim that cannot read the review's lock file retries for half a second, then reports the error and says to close it.**

- It covers a change finishing saving and one about to start.
- A lasting failure keeps the review locked by this Neovim until you close it.

| Situation | What you'll see |
|---|---|
| The read fails for under half a second, then works | Nothing; the change is saved as usual |
| Still failing as a change finishes saving | The change is saved, with the error notification `review: Could not read <lock>/pid (<error>): the review's lock stays held by this Neovim. Close this Neovim to free it for the others.` |
| Still failing as a change starts | The change is not made: the same error, not `Timed out waiting for the lock`; an add also warns "not added" |

**Breaks or can't be undone:** nothing.

**Not in this bean:** an unreadable pid file read apart from a missing one, quickfix-review-nvim-w7n0; simulated descriptor exhaustion, quickfix-review-nvim-6ain.

**My choices, unconfirmed:** a retry every 10 ms for 0.5 s; the message text, which names closing though this Neovim's next change also clears the lock once reads work [E3]; a failed release is notified, not returned, as the change was saved; the lock is left, not removed.

**Background**: a lock error reaches the user as `with_lock` returning false and the error, which `mutate_at` shows as `review: <error>`, and an add repeats in its "not added" warning [E4]. quickfix-review-nvim-w7n0 tells an unreadable pid file from a missing or torn one.

**Root cause**:

1. A failed read of the lock's own pid file gives nil [E1].
2. `release` sees nil, not this pid, and leaves the lock; `take`'s read-back calls it `'lost'` and `with_mkdir` retries until its 1 s timeout [E2].
3. The lock names a running Neovim, so others time out [E3].

**Reproduction**: in `test_lock.lua`, `file.disk.open` failing `EMFILE` for reads of `<loc.lock>/pid` after the function ran: `with_lock` returns true and the lock is left naming this process.

**Expected**: the read is retried and the lock released.

## The edit

### Commit 1: Check the lock's own pid in one place

`holds(store, lockdir, fs)`, returning whether `read_pid` gives the store's pid, replaces the comparison in `release` and in `take`'s read-back [E2]. No behaviour changes.

### Commit 2: Retry an unreadable own pid read, then report it

`holds` retries w7n0's unreadable result every 10 ms on the store's wait until 0.5 s of its `hrtime` have passed since the first failure; any other result returns at once and is handled as today. `stale` and `break_lock` still read once.
- `release`: still unreadable → the lock is left, `vim.notify` raises the message at ERROR, and `with_mkdir` returns true and the function's results; an error the function raised is still rethrown after.
- `take`: still unreadable → returns nil and the message, so `with_mkdir` returns false and the function does not run; the lock is left.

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

- [ ] (commit 1) `test_lock.lua`, `file.disk.open` failing `EMFILE` for one read of `<loc.lock>/pid` right after the lock is taken → the function runs once and the lock is released, before and after the commit.
- [ ] (commit 2) The same stub failing twice after the function ran → `with_lock` returns true and its results, the lock folder gone, nothing notified; failing every time after it ran → true and its results, one ERROR notification with the message, the folder left naming this process, within 0.7 s.
- [ ] (commit 2) Failing every read after the lock is taken → false and the message, not `Timed out`, the function not run, the folder left naming this process, within 0.7 s.
- [ ] (commit 2) A pid read giving `ENOENT` (the lock moved away) or another process's pid is read once, not retried.

### Manual

- [ ] (commit 2) Retry zero times: the release case failing twice fails.

## Other steps

- [ ] (commit 2) `docs/journal.md`, Locking: the retry, the message and why the lock is left.

## Do not

- Do not retry a missing, torn or other pid: a contested release or a moved lock would wait half a second for nothing.
- Do not remove the lock when the read stays unreadable: it cannot be shown to be this Neovim's.
- Do not return false once the function ran: callers read false as "not run" and would report a saved change as not added [E4].

---

## Evidence

### Code

**E1.** `lua/review/store/lock.lua` `read_pid` returns nil for any failed read of `<lock>/pid`, through `file.read`, which gives the libuv error name of a failed open.

**E2.** `lua/review/store/lock.lua` `release` removes the lock only when `read_pid` gives the store's own pid; `take` returns `'ok'` only when its read-back gives it, else `'lost'`, which `with_mkdir` retries after a 5 ms wait until `WAIT_MS` (1000), then returns `Timed out waiting for the lock <path>`.

**E3.** `lua/review/store/lock.lua` `stale` judges a lock naming the attempting store's own pid stale, and one naming another live pid not, which `with_mkdir` then waits on until the timeout.

**E4.** `lua/review/store/lock.lua` `with_lock` returns `true` and the function's results, or false and an error with the function not run; `lua/review/store/sync.lua` `mutate_at` shows a lock error as `review: <error>` at ERROR; `lua/review/edit.lua` warns `comment was not added (<error>)`.
