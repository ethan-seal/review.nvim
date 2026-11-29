#!/usr/bin/env bash
# Type-check lua/, plugin/ and scripts/ with lua-language-server: scripts/typecheck.sh
#
# Types come from `---@` comments and Neovim's own runtime (.luarc.json).
# VIMRUNTIME is taken from the nvim on PATH, never an inherited value. Exits
# non-zero on any warning; test/ is not checked (see .luarc.json).
set -euo pipefail

if ! command -v lua-language-server >/dev/null 2>&1; then
  echo 'typecheck: lua-language-server not found (try: nix shell nixpkgs#lua-language-server)' >&2
  exit 1
fi

cd "$(dirname "$0")/.."

VIMRUNTIME="$(nvim --headless --clean -c 'lua io.stdout:write(vim.env.VIMRUNTIME)' -c 'qall' 2>&1)"
export VIMRUNTIME

log="$(mktemp -d)"
trap 'rm -rf "$log"' EXIT

lua-language-server --check=. --checklevel=Warning --check_format=pretty --logpath="$log"
