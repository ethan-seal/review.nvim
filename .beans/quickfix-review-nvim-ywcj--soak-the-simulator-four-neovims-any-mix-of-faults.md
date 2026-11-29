---
# quickfix-review-nvim-ywcj
title: 'Soak the simulator: four Neovims, any mix of faults, nightly and on the server'
status: draft
type: epic
priority: normal
created_at: 2026-11-29T20:29:22Z
updated_at: 2026-11-29T20:46:58Z
---

## Review

**Decision: Grow the simulated tests into a soak run nightly on GitHub Actions and for hours on the server.**
- Up to four Neovims that crash and restart; every fault kind alone, in pairs and all together; many more seeds.
- Every failure still replays alone from its seed and fault combination.
- Tests and test tooling only. The plugin changes only where a soak finds a real fault, and that fix is filed first as its own bug.
- A failure found unattended becomes a GitHub issue labelled `soak-failure`, from either place.

**Breaks or can't be undone:** nothing.

**Not in this epic:** a disk that acknowledges a flush it did not do, or tears a sector, not planned; running the regular suite on push, not planned.

**My choices, unconfirmed:** none beyond each bean's own.

## Subtasks, in order

| Bean | What | Blast radius | Workable now |
|---|---|---|---|
| quickfix-review-nvim-b9m6 (refactor) | The checks run after a Neovim is killed, shared by every simulated test; one record of each Neovim's tries for the lock | tests | yes |
| quickfix-review-nvim-91zq | Choose which seeds run with an environment variable, 500 default seeds, `scripts/soak.sh` | tests | yes |
| quickfix-review-nvim-sssq | Two to four Neovims, crashed at any file operation and restarted later; a save cut off by the crash leaves none, part or all of it on disk | tests | after b9m6 |
| quickfix-review-nvim-5imt | One test that runs every fault alone, in every pair and all together; crashes, clock jumps and power cuts | tests | after b9m6, sssq, 91zq |
| quickfix-review-nvim-mjua | Faults where a Neovim freezes, runs out of open files, or finds a file in place of its lock | tests | after b9m6, 5imt |
| quickfix-review-nvim-3lbc | `scripts/soak-report.sh` files each failure as a `soak-failure` issue | issues | after 91zq |
| quickfix-review-nvim-1iip | Nightly GitHub Actions soak | CI | after 91zq, 3lbc |
| quickfix-review-nvim-l702 (human-only) | Server token that can file issues; `gh` signed in again locally | credentials | yes (you) |
| quickfix-review-nvim-8az7 | `scripts/soak-remote.sh`: soak on `ssh server` as a systemd user unit | server | after 91zq, 3lbc, l702 |
| quickfix-review-nvim-7sco | `scripts/soak-remote.sh dispatch` starts the nightly workflow | CI | after 8az7, 1iip |

## What every run checks

The invariants the beans carry over from today's properties, and must keep:
- **No lost or invented comment.** After a final sync, each live Neovim's comments equal those an independent oracle reads from the files. The files hold every add that returned success: before a crash, and before a power cut once it was fsynced.
- **Atomic appends.** Of an append cut short, only a prefix of whole events is logged. A torn temp never reaches its name, temps stay under `local/tmp`, and the marker files are whole.
- **Mutual exclusion.** Never two Neovims in the locked function. The lock is free once every Neovim is done.
- **The lock comes back.** The first attempt made alone after a crash or a reboot succeeds within its deadline, unless a live process holds the lock's pid. Then it times out, and it never breaks that live lock.
- **Snapshots.** Every snapshot file hashes to its name, and every acknowledged snapshot reads back its lines.
- **Determinism.** One seed run twice gives the same trace.

## Shared hazards

- `test/sim_fs.lua` is edited by sssq, 5imt and mjua, in that order. Each lands on the tree the previous one left and updates the header's model of processes, time and disk.
- GitHub Actions minutes: standard runners are free for public repos (4 vCPU) and drawn from the plan's included usage for private ones (2 vCPU). In a public repo, scheduled workflows stop after 60 days with no repository activity (GitHub docs, read 2026-11-29).

## Acceptance for the whole arc

- Every bean above completed.
- `scripts/test.sh` → exit 0, with `faults` among the simulated tests and no per-fault property left in `test_sim_kill.lua`, `test_sim_power.lua`, `test_sim_freeze.lua`, `test_sim_fds.lua` or `test_sim_lock_file.lua`.
- One nightly run and one server soak complete green, and each files an issue on a branch that skips an fsync.
