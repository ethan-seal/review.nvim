---
# quickfix-review-nvim-l702
title: Give the server a GitHub token that can file soak issues
status: draft
type: task
priority: normal
tags:
    - human-only
created_at: 2026-11-29T20:32:02Z
updated_at: 2026-11-29T20:46:34Z
parent: quickfix-review-nvim-ywcj
---

## Review

**Decision: Put a GitHub token that can only open and comment on issues of this repo on the server, and sign `gh` back in on your machine.**
- Credential handoff for the server soak, which files its failures as issues the same way the nightly workflow does.
- Nothing in the repo changes.

| Situation | What you'll see |
|---|---|
| The server soak finds a failure | an issue or comment on `ethan-seal/review.nvim`, made with this token |
| `gh workflow run soak.yml` from your machine | the nightly workflow starts, through your own sign-in |

**Breaks or can't be undone:** nothing; the token can be revoked from GitHub's token settings.

**Not in this bean:** the script that uses the token, quickfix-review-nvim-8az7.

**My choices, unconfirmed:** the token file is `~/.config/review-soak/gh-token` on the server; the token expires after one year.

**Background.** `gh` on your machine reports its saved token invalid [E1]. The server has no `gh` [E2], so Verify runs it through `nix run nixpkgs#gh`.

## The edit

### The server's token

Needed before quickfix-review-nvim-8az7's Verify.

1. (you) GitHub → Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token.
   - Name: `review-soak server`
   - Expiration: 1 year
   - Repository access: Only select repositories → `ethan-seal/review.nvim`
   - Permissions → Repository → Issues: Read and write. Metadata: read is added on its own. Nothing else.
2. (you) On the server: `mkdir -p ~/.config/review-soak && chmod 700 ~/.config/review-soak`, then `(umask 077; read -rs t && printf '%s\n' "$t" > ~/.config/review-soak/gh-token)` and paste the token, so it stays out of the shell history.

### Your machine's sign-in

3. (you) `gh auth login -h github.com`, with a sign-in that can run workflows on the repo (the browser flow's default scopes do).

## Verify

### Manual

- [ ] (you) `ssh server 'stat -c %a ~/.config/review-soak/gh-token'` prints `600`.
- [ ] (you) `ssh server 'GH_TOKEN=$(cat ~/.config/review-soak/gh-token) nix run nixpkgs#gh -- issue list -R ethan-seal/review.nvim --limit 1'` exits 0.
- [ ] (you) `gh auth status` on your machine shows the account signed in, with no "token is invalid".

## Do not

- Do not paste the token into a bean, a commit or a chat.

---

## Evidence

### Outside

**E1.** `gh auth status` on the workstation, 2026-11-29: "Failed to log in to github.com account ethan-seal (default) … The token in default is invalid."

**E2.** `ssh server`, 2026-11-29: NixOS with Linux 6.18.64, Neovim 0.12.6, `systemd-run` and `git` present, `gh` missing, lingering enabled for `ethans`, 20 CPUs.
