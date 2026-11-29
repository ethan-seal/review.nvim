---
# quickfix-review-nvim-8az7
title: Start a soak on the server over ssh as a systemd user unit
status: draft
type: feature
priority: normal
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:51:36Z
parent: quickfix-review-nvim-ywcj
blocked_by:
    - quickfix-review-nvim-91zq
    - quickfix-review-nvim-l702
    - quickfix-review-nvim-3lbc
---

## Review

**Decision: `scripts/soak-remote.sh` starts a soak of the current commit on `ssh server` in the background, and files failures like the nightly workflow.**
- The soak keeps running after you disconnect and is removed when it ends: a long soak on 20 CPUs, for hours.
- On a failure the server runs `scripts/soak-report.sh`, so a server failure opens or comments on the same `soak-failure` issue as a nightly one.

| Situation | What you'll see |
|---|---|
| `scripts/soak-remote.sh start --minutes 240` | `started review-soak-<sha>-<time> on server (<commit>); logs: scripts/soak-remote.sh logs <unit>` |
| `status`, `logs <unit>`, `stop <unit>`, `fetch <unit>` | the server's soak units with their state; that unit's journal; the unit stopped; its `soak-out` copied to `soak-out/<unit>/` |
| A server soak finds a failure | the issue or comment the nightly workflow would make, its text naming the unit (`review-soak-<sha>-<time>`) and the server |
| A server soak fails with no token file on the server | the unit's journal says `soak-report: no token at ~/.config/review-soak/gh-token; failure not filed` |

**Breaks or can't be undone:** nothing.

**Not in this bean:** the token, quickfix-review-nvim-l702; the soak, quickfix-review-nvim-91zq; the report, quickfix-review-nvim-3lbc; starting the nightly workflow from this script, quickfix-review-nvim-7sco.

**My choices, unconfirmed:**
- The host is `server`, overridable with `REVIEW_SOAK_HOST`.
- Each commit goes to `~/review-soak/<sha>` on the server.
- `--minutes` defaults to 240 and `--jobs` to the server's CPU count minus 2.
- `start` soaks the commit at HEAD and warns when the working tree has uncommitted changes.

**Background.** The server runs NixOS with Neovim 0.12.6 and `systemd-run`, and lingering is enabled, so user units outlive the ssh session. It has no `gh` [E1].

## The edit

### Commit 1: Start, list, follow, stop and fetch server soaks

`scripts/soak-remote.sh <command>` runs on your machine and reaches the server only through `ssh` and `scp` to `$REVIEW_SOAK_HOST`.
- `start` bundles HEAD with `git bundle`, copies the bundle, and checks that commit out into `~/review-soak/<sha>`, reusing it if it is there. It runs `systemd-run --user --unit=review-soak-<sha12>-<time> --collect -p RuntimeMaxSec=<minutes + 30 min>` on a wrapper there, which runs `scripts/soak.sh`.
- `status`, `logs`, `stop` and `fetch` wrap `systemctl --user`, `journalctl --user -u` and `scp -r`.

### Commit 2: File server soak failures as issues

When the soak fails and the token file exists, the wrapper reads `GH_TOKEN` from the file and runs `scripts/soak-report.sh` with `gh` from `nix run nixpkgs#gh`; with no file it logs the "failure not filed" line. A comment where it reads the file says: read `GH_TOKEN` here, never through `systemd-run --setenv` or `ExecStart`, which both show in `systemctl show`.

## Verify

### Tests

```sh
bash -n scripts/soak-remote.sh
```
→ exit 0

### Manual

- [ ] (commit 1) `scripts/soak-remote.sh start --minutes 3`, then `status` lists the unit as active. After it ends, `fetch` brings back a `summary.txt` with no failure, and the unit is gone from `systemctl --user list-units` on the server.
- [ ] (commit 1) Close the ssh connection mid-soak: the unit keeps running and `status` still lists it.
- [ ] (commit 2) From a branch where `log.append` skips its fsync, `start --minutes 3`. An issue or comment `Soak failure: <check>` appears, naming the unit. `ssh server systemctl --user show <unit> -p ExecStart -p Environment` holds no token.

## Do not

- Do not edit a checkout under `~/review-soak/` on the server: `start` reuses it by commit, so a failure would name the wrong commit.

---

## Evidence

### Outside

**E1.** `ssh server`, 2026-11-29: NixOS with Linux 6.18.64, Neovim 0.12.6, `systemd-run` and `git` present, `gh` missing, lingering enabled for `ethans`, 20 CPUs.
