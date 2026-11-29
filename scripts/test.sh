#!/usr/bin/env bash
# Run the test suite hermetically: scripts/test.sh [test/test_x.lua ...]
#
# --clean skips the user's init.lua and installed plugins, so only this
# checkout (QFR_TEST_ROOT, prepended to rtp by test/init.lua) is loaded.
# XDG_DATA_HOME points at a throwaway directory, so stdpath('data') (the
# default storage dir and the legacy global file) never touches real data, and
# tests run with a throwaway working directory (QFR_TEST_WORKDIR), so relative
# writes such as test_file.txt never land in the repo. XDG_STATE_HOME is
# throwaway too, so swap files go to this run's own directory: a shared swap
# dir lets another Nvim (a concurrent test run, or your editor) holding a swap
# file for the same path fail an :edit with E325 or E303. QFR_TEST_HERMETIC
# marks the run as hermetic: test/init.lua refuses to run without it.
#
# Optional arguments are test files (relative to the repo root) to run instead
# of the full suite. Exits non-zero if any test fails.
#
# After the suite, whatever it ran, scripts/typecheck.sh runs and its output
# is printed: a type warning never changes this script's exit status.
set -euo pipefail

cd "$(dirname "$0")/.."

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/data" "$tmp/state" "$tmp/work"

export XDG_DATA_HOME="$tmp/data"
export XDG_STATE_HOME="$tmp/state"
export QFR_TEST_WORKDIR="$tmp/work"
export QFR_TEST_ROOT="$PWD"
export QFR_TEST_HERMETIC=1
export QFR_TEST_FILES="$*"

status=0
nvim --headless --clean -c 'lua dofile("test/run.lua")' -c 'qall' || status=$?

scripts/typecheck.sh || true
exit "$status"
