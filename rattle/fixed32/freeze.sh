#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
export ZIG_GLOBAL_CACHE_DIR="$PWD/.zig-cache/global"
mkdir -p .zig-cache
run=$(mktemp -d .zig-cache/freeze32.XXXXXXXX)
echo "$run"
git init -q --object-format=sha1 "$run/ref"
mkdir "$run/ref/ledger"
cp rattle/fixed32/root.zig "$run/ref/ledger/"
git -C "$run/ref" add -- ledger/root.zig
GIT_AUTHOR_DATE=2026-12-27T02:00:00Z GIT_COMMITTER_DATE=2026-12-27T02:00:00Z \
    git -C "$run/ref" -c user.name=Fixture -c user.email=demo@example.invalid \
    -c commit.gpgsign=false commit -qm ledger -- ledger/root.zig
zig build-exe -O ReleaseSafe -fno-llvm -fstrip forge.zig -femit-bin="$run/owner"
"$run/owner" forge-module "$run/ref" HEAD ledger "$run/bundle.json"
if [[ -e rattle/fixed32/bundle.json ]]; then cmp "$run/bundle.json" rattle/fixed32/bundle.json; fi
