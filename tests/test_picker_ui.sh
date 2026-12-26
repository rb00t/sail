#!/usr/bin/env bash
# Interactive tests for the results picker and the fzf sources screen, driven
# through tmux (see test_wlist_ui.sh for why). search.py is replaced by a
# stand-in for the results picker, so nothing touches the network.
set -euo pipefail

for dep in tmux fzf; do
    if ! command -v "$dep" >/dev/null 2>&1; then
        if [ -n "${CI:-}" ]; then
            printf '%s not installed — CI requires it\n' "$dep" >&2
            exit 1
        fi
        printf 'skip: %s not installed\n' "$dep"
        exit 0
    fi
done

cd "$(dirname "$0")/.."

PASS=0 FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$1" "$(pane | grep -v '^ *$' | head -30)"; }

W="$(mktemp -d)"; SESS="sail_picker_test_$$"
cleanup() { tmux kill-session -t "$SESS" 2>/dev/null || true; rm -rf "$W"; }
trap cleanup EXIT

pane() { tmux capture-pane -t "$SESS" -p 2>/dev/null || true; }
send() { tmux send-keys -t "$SESS" "$@"; }
wait_for() {  # $1 = regex; fails after 10 s
    local _
    for _ in $(seq 1 50); do
        if pane | grep -qE "$1"; then return 0; fi
        sleep 0.2
    done
    return 1
}
start() {  # $1 = window height, $2 = command
    tmux kill-session -t "$SESS" 2>/dev/null || true
    tmux new-session -d -s "$SESS" -x 100 -y "$1" \
        "env TERM=xterm-256color HOME='$W/home' $2; echo SAIL_EXITED=\$?; sleep 30"
}
check() {  # $1 = label, $2 = regex to wait for
    if wait_for "$2"; then ok "$1"; else fail "$1"; fi
}

mkdir -p "$W/home" "$W/app"
cp -R bin lib "$W/app/"
cat > "$W/app/lib/search.py" <<'EOF_PY'
rows = [(90, "1.0GB", "Alpha show"), (80, "9.0GB", "Beta film"),
        (70, "2.0GB", "Alpha film"), (60, "5.0GB", "Alpha long " + "x" * 90 + " THE-END")]
for i, (seed, size, title) in enumerate(rows):
    print(i, seed, size, "tpb", title, "3d ago",
          "magnet:?xt=urn:btih:" + str(i) * 40, sep="\t")
EOF_PY
SAIL="SAIL_WLIST='$W/wl.tsv' bash '$W/app/bin/sail' demo"
CURSOR='(▌|>|▶).*'

# --- 1. preview ------------------------------------------------------------
start 40 "$SAIL"
check "the preview describes the highlighted result" '90 seeders +1.0GB +from tpb +added 3d ago'
send Up
send -l "long"
check "the preview shows the end of a long title" 'THE-END'
send C-u

# --- 2. ctrl-t and ctrl-x keep the filter and the row ----------------------
send -l "alpha"
wait_for ' 3/4' || true
send Down
wait_for '70 seeders' || true
send C-t
if wait_for 'sort \(size\)' && wait_for '70 seeders' && wait_for ' 3/4'; then
    ok "ctrl-t keeps the filter and the highlighted row"
else
    fail "ctrl-t lost the filter or the row"
fi
# sizes among the matches: 5.0 (long), 2.0 (film), 1.0 (show)
ORDER="$(pane | grep -oE '[0-9]\.0GB +tpb' | cut -c1 | paste -sd, -)"
if [ "$ORDER" = "5,2,1" ]; then
    ok "a filtered list follows the chosen order"
else
    fail "filtered order is [$ORDER], want 5,2,1"
fi
send C-x
if wait_for 'saved to watchlist: Alpha film' && wait_for '70 seeders' && wait_for ' 3/4'; then
    ok "ctrl-x keeps the filter and the highlighted row"
else
    fail "ctrl-x lost the filter or the row"
fi
send Enter
wait_for 'stream, download, or back' || true
send b
if wait_for 'sort \(size\)' && wait_for '70 seeders' && wait_for ' 3/4'; then
    ok "back returns to the same filter, order and row"
else
    fail "back lost the place"
fi
send C-u
send -l "nomatch"
wait_for ' 0/4' || true
send Enter
sleep 0.7
if wait_for ' 0/4' && ! pane | grep -q SAIL_EXITED; then
    ok "enter on an empty filter stays in the list"
else
    fail "enter on an empty filter left the picker"
fi
send Escape
check "esc exits 0" 'SAIL_EXITED=0'

# --- 3. short windows give their lines to the list -------------------------
start 18 "$SAIL"
wait_for 'Beta film' || true
if ! pane | grep -q 'added 3d ago'; then
    ok "no preview in a short window"
else
    fail "preview shown in a short window"
fi

# --- 4. the watchlist keeps its place after a removal ----------------------
for i in 1 2 3; do
    printf 'Entry %s\tmagnet:?xt=urn:btih:%040d\t176000000%s\n' "$i" "$i" "$i"
done > "$W/wl3.tsv"
start 40 "SAIL_WLIST='$W/wl3.tsv' bash bin/sail wlist entry"
wait_for 'Entry 1' || true
send Down
sleep 0.5
send C-x
if wait_for 'removed from watchlist: Entry 2' && wait_for "$CURSOR"'Entry 1' \
   && wait_for '> entry'; then
    ok "removing keeps the filter and moves to the next entry"
else
    fail "watchlist removal lost the place"
fi

# --- 5. sources screen -----------------------------------------------------
CONF="$W/sources.conf"
SRC="SAIL_SOURCES='$CONF' bash bin/sail sources"
start 40 "$SRC"
check "sources: defaults are ticked" '\(6\)'
check "sources: often-blocked sites are marked" '1337x.*often blocked'
send Enter
check "sources: enter without a change writes nothing" 'nothing changed'
if [ ! -e "$CONF" ]; then ok "sources: no file created"; else fail "sources: created a file"; fi

start 40 "$SRC"
wait_for '\(6\)' || true
send Tab
wait_for '\(5\)' || true
send Enter
wait_for '5 of 13 enabled' || true
if [ -f "$CONF" ] && ! grep -qx tpb "$CONF" && [ "$(wc -l < "$CONF" | tr -d ' ')" -eq 5 ]; then
    ok "sources: tab and enter save the change"
else
    fail "sources: saved [$(paste -sd, - < "$CONF" 2>/dev/null)]"
fi

start 40 "$SRC"
wait_for '\(5\)' || true
send C-a
wait_for '\(13\)' || true
send Escape
wait_for 'not saved' || true
if [ "$(wc -l < "$CONF" | tr -d ' ')" -eq 5 ]; then
    ok "sources: esc saves nothing"
else
    fail "sources: esc changed the file"
fi

start 40 "$SRC"
wait_for '\(5\)' || true
send C-d
wait_for '\(0\)' || sleep 1
send Enter
if wait_for 'no sources enabled' && [ -f "$CONF" ] && [ ! -s "$CONF" ]; then
    ok "sources: none ticked saves an empty list, with a warning"
else
    fail "sources: none ticked saved [$(paste -sd, - < "$CONF")]"
fi

tmux kill-session -t "$SESS" 2>/dev/null || true
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
