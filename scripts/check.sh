#!/bin/sh
# Local checks shared by the opt-in Git hook and manual verification.
set -eu
root=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
cd "$root"

cargo fmt --all --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked

if [ -n "${LUA54:-}" ]; then
    lua54=$LUA54
elif command -v lua5.4 >/dev/null 2>&1; then
    lua54=lua5.4
elif command -v lua54 >/dev/null 2>&1; then
    lua54=lua54
else
    printf '%s\n' 'Lua 5.4 CLI not found: standalone Lua rule tests skipped.'
    exit 0
fi

for suite in tests/*_rules.lua; do
    "$lua54" "$suite"
done
