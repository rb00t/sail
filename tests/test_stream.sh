#!/usr/bin/env bash
# Tests for what happens around a running torrent engine: who can reach the
# stream server, what a stalled stream looks like, which files are offered,
# and the ETA. A stand-in webtorrent module keeps it offline and exact.
set -euo pipefail

cd "$(dirname "$0")/.."
PASS=0 FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

if ! command -v node >/dev/null 2>&1; then
    if [ -n "${CI:-}" ]; then echo "node not found — CI requires it" >&2; exit 1; fi
    echo "node not found — skipping"; exit 0
fi

W="$(mktemp -d)"
PID=""
cleanup() {
    if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; fi
    rm -rf "$W"
}
trap cleanup EXIT

# --- the stand-in: two 10 MB files, 1 MB/s, file 0 half done, never moving --
mkdir -p "$W/mod" "$W/work" "$W/bin" "$W/out"
printf '{"type":"module"}\n' > "$W/mod/package.json"
cat > "$W/mod/index.js" <<'EOF_JS'
import http from 'http'
import { EventEmitter } from 'events'
const MB = 1048576
export default class extends EventEmitter {
  add () {
    const t = new EventEmitter()
    const file = (path, progress) => ({ path, length: 10 * MB, progress, done: false, select () {} })
    Object.assign(t, {
      files: [file('a.mkv', 0.5), file('b.mkv', 0)],
      wires: [], numPeers: 0, uploaded: 0, uploadSpeed: 0, ratio: 0,
      length: 20 * MB, downloaded: 5 * MB, downloadSpeed: MB, timeRemaining: 15000
    })
    setImmediate(() => t.emit('ready'))
    return t
  }

  createServer () { return { server: http.createServer((q, r) => r.end('x')) } }
  destroy (cb) { cb() }
}
EOF_JS

# --- 1. loopback only, and the ETA counts just the picked file -------------
node lib/wt.js "$W/mod" serve id "$W/out" 0 '{}' > "$W/serve.log" 2>&1 &
PID=$!
for _ in $(seq 1 40); do
    if grep -q '^STATUS' "$W/serve.log"; then break; fi
    sleep 0.25
done
LISTEN="$(lsof -nP -p "$PID" -a -iTCP -sTCP:LISTEN 2>/dev/null | awk '/LISTEN/ { print $9 }')"
case "$LISTEN" in
    127.0.0.1:*) ok "stream server listens on loopback only" ;;
    *) fail "stream server listens on [$LISTEN]" ;;
esac
ETA="$(awk -F'\t' '/^STATUS/ { print $9; exit }' "$W/serve.log")"
if [ "$ETA" = "5s" ]; then
    ok "eta covers the picked file, not the whole torrent"
else
    fail "eta: got [$ETA] want [5s]"
fi
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
PID=""

# --- 2. a stalled stream says so and fails, instead of freezing ------------
printf '0\t10.0MB\ta.mkv\ta.mkv\n' > "$W/work/files.tsv"
printf '#!/bin/sh\nsleep 6\n' > "$W/bin/mpv"
chmod +x "$W/bin/mpv"
rc=0
export W
PATH="$W/bin:$PATH" SAIL_PLAYER=mpv SAIL_STALL_TIMEOUT=1 bash -c '
    set -euo pipefail
    WORK="$W/work" LIB_DIR=lib WTMOD="$W/mod" OPTS_JSON="{}"
    . lib/dashboard.sh
    . lib/torrent.sh
    sail_videos stream
    rc=0
    sail_stream magnet:x "$WORK/hash.torrent" Title || rc=$?
    stop_render
    exit "$rc"
' > "$W/stall.out" 2>&1 || rc=$?
if [ "$rc" -eq 1 ] && grep -q 'stream stopped: stalled: no data received' "$W/stall.out"; then
    ok "a stalled stream shows the reason and exits 1"
else
    fail "stalled stream: rc=$rc tail=[$(tail -3 "$W/stall.out" | cat -v)]"
fi

# --- 2b. player output stays out of the dashboard; a failure is shown ------
play() {  # $1 = body of the stand-in player; output in $W/play.out
    printf '#!/bin/sh\n%s\n' "$1" > "$W/bin/mpv"
    rc=0
    PATH="$W/bin:$PATH" SAIL_PLAYER=mpv bash -c '
        set -euo pipefail
        WORK="$W/work" LIB_DIR=lib WTMOD="$W/mod" OPTS_JSON="{}"
        . lib/dashboard.sh
        . lib/torrent.sh
        sail_videos stream
        rc=0
        sail_stream magnet:x "$WORK/hash.torrent" Title || rc=$?
        stop_render
        kill "$WT_PID"
        exit "$rc"
    ' > "$W/play.out" 2>&1 || rc=$?
}
play 'echo PLAYER_NOISE; echo PLAYER_NOISE >&2; sleep 1'
if [ "$rc" -eq 0 ] && grep -q STREAMING "$W/play.out" && ! grep -q PLAYER_NOISE "$W/play.out"; then
    ok "player output does not reach the terminal"
else
    fail "player output: rc=$rc"
fi
play 'echo cannot open display >&2; exit 2'
if [ "$rc" -eq 2 ] && grep -q 'mpv exited with an error (2)' "$W/play.out" \
   && grep -q 'cannot open display' "$W/play.out"; then
    ok "a failing player shows its own error"
else
    fail "failing player: rc=$rc tail=[$(tail -4 "$W/play.out" | cat -v)]"
fi

# --- 3. torrents without video --------------------------------------------
offer() {  # $1 = mode; prints the offered ids
    WORK="$W/work" bash -c '. lib/torrent.sh; sail_videos "$1"
        printf "%s\n" "$VIDS" | cut -f1 | paste -sd, -' _ "$1"
}
expect() {  # $1 = label, $2 = mode, $3 = expected ids
    local got
    got="$(offer "$2")"
    if [ "$got" = "$3" ]; then ok "$1"; else fail "$1: got [$got] want [$3]"; fi
}
printf '0\t3.0GB\tdisk.iso\tdisk.iso\n1\t1.0KB\tSUMS\tSUMS\n' > "$W/work/files.tsv"
expect "no video, download: every file is offered" download "0,1"
expect "no video or audio, stream: nothing is offered" stream ""
rc=0
OUT="$(PATH="$W/bin:$PATH" SAIL_PLAYER=mpv WORK="$W/work" WTMOD=x DIM="" RST="" bash -c '
    . lib/torrent.sh; sail_videos stream; sail_stream m t T' 2>&1)" || rc=$?
case "$rc:$OUT" in
    1:*"nothing to play"*) ok "streaming it explains why, exit 1" ;;
    *) fail "streaming an ISO: rc=$rc [$OUT]" ;;
esac
printf '0\t9.0MB\t1.flac\t1.flac\n1\t1.0KB\tcover.jpg\tcover.jpg\n' > "$W/work/files.tsv"
expect "an album streams its audio files" stream "0"
printf '0\t1.0GB\ta.mkv\ta.mkv\n1\t1.0KB\ta.nfo\ta.nfo\n' > "$W/work/files.tsv"
expect "with video, only video is offered" download "0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
