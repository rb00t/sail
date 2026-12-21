#!/usr/bin/env bash
# Tests for which node runs wt.js, and what sail says when it fails.
# Fully offline: webtorrent and node are stand-in scripts.
# stub bodies are single-quoted on purpose: they expand when the stub runs
# shellcheck disable=SC2016
set -euo pipefail

cd "$(dirname "$0")/.."
PASS=0 FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

W="$(mktemp -d)"
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

. lib/wtdir.sh

stub() {  # $1 = path, $2 = shebang line, $3 = body
    printf '%s\n%s\n' "$2" "${3:-}" > "$1"
    chmod +x "$1"
}

# --- find_webtorrent_node --------------------------------------------------
mkdir -p "$W/pinned" "$W/cellar" "$W/bin" "$W/envbin" "$W/gone" "$W/sh"
stub "$W/pinned/node" '#!/bin/sh'
stub "$W/cellar/webtorrent" "#!$W/pinned/node"
ln -s ../cellar/webtorrent "$W/bin/webtorrent"
stub "$W/envbin/webtorrent" '#!/usr/bin/env node'
stub "$W/gone/webtorrent" "#!$W/nowhere/node"
stub "$W/sh/webtorrent" '#!/bin/bash'

pick() { ( PATH="$1:/usr/bin:/bin"; find_webtorrent_node ); }

check_pick() {  # $1 = label, $2 = bin dir, $3 = expected
    local got
    got="$(pick "$2" || true)"
    if [ "$got" = "$3" ]; then ok "$1"; else fail "$1: got [$got] want [$3]"; fi
}
check_pick "uses the node in webtorrent's shebang, through a symlink" \
    "$W/bin" "$W/pinned/node"
check_pick "env shebang: node from PATH" "$W/envbin" node
check_pick "shebang node that no longer exists: node from PATH" "$W/gone" node
check_pick "shell wrapper: node from PATH" "$W/sh" node
check_pick "no webtorrent: node from PATH" "$W/nowhere" node

# --- sail_read_meta --------------------------------------------------------
read_meta() {  # $1 = stand-in node; output goes to $W/out
    rm -rf "$W/work"; mkdir -p "$W/work"
    NODE_BIN="$1" SAIL_META_WAIT=1 W="$W" bash -c '
        set -euo pipefail
        . lib/torrent.sh
        stop_pid() { kill "$1" 2>/dev/null || true; }
        SPIN=(. . . . . . . . . .) CYN="" RST="" DIM="" YLW=""
        LIB_DIR=lib WTMOD=unused WORK="$W/work"
        sail_read_meta "magnet:?xt=urn:btih:0"
    ' >"$W/out" 2>&1 || true
}

stub "$W/broken-node" '#!/bin/sh' \
    'echo run >> "$0.runs"; echo "dyld[1]: Library not loaded: libllhttp.9.4.dylib" >&2; kill -ABRT $$'
read_meta "$W/broken-node"
if grep -q 'Library not loaded: libllhttp' "$W/out"; then
    ok "crash: shows the real error"
else
    fail "crash: out=[$(tr '\n' ' ' < "$W/out")]"
fi
if [ "$(wc -l < "$W/broken-node.runs" | tr -d ' ')" = 1 ]; then
    ok "crash: not retried"
else
    fail "crash: retried"
fi

stub "$W/silent-node" '#!/bin/sh' 'exit 3'
read_meta "$W/silent-node"
if grep -q 'exit status 3' "$W/out"; then
    ok "silent failure: shows the exit status"
else
    fail "silent failure: out=[$(tr '\n' ' ' < "$W/out")]"
fi

stub "$W/slow-node" '#!/bin/sh' 'echo run >> "$0.runs"; exec sleep 30'
read_meta "$W/slow-node"
if [ "$(wc -l < "$W/slow-node.runs" | tr -d ' ')" = 2 ] \
   && ! grep -q "couldn't run" "$W/out"; then
    ok "timeout: still retried, not reported as a crash"
else
    fail "timeout: out=[$(tr '\n' ' ' < "$W/out")]"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
