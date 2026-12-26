#!/usr/bin/env bash
# Tests for install.sh that don't touch the machine: argument handling and a
# full --dry-run. The dry run must describe the install (deps, package swap,
# PATH) without creating or modifying anything.
set -euo pipefail

cd "$(dirname "$0")/.."

PASS=0 FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

W="$(mktemp -d)"
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

# --- help and bad options --------------------------------------------------
RC=0
bash install.sh --help > "$W/help" 2>&1 || RC=$?
if [ "$RC" -eq 0 ] && grep -q -- '--dry-run' "$W/help"; then
    ok "--help exits 0 and documents --dry-run"
else
    fail "--help: rc=$RC"
fi
RC=0
bash install.sh --nonsense > "$W/bad" 2>&1 || RC=$?
if [ "$RC" -ne 0 ]; then
    ok "unknown option exits non-zero"
else
    fail "unknown option exited 0"
fi

# --- a dry run changes nothing --------------------------------------------
mkdir -p "$W/home" "$W/fakebin"
printf '#!/bin/sh\nexit 1\n' > "$W/fakebin/brew"
chmod +x "$W/fakebin/brew"
printf 'export KEEP=1\n' > "$W/home/.zshrc"
cp "$W/home/.zshrc" "$W/zshrc.before"

RC=0
HOME="$W/home" PATH="$W/fakebin:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash install.sh --dry-run > "$W/dry" 2>&1 || RC=$?

if [ "$RC" -eq 0 ] && grep -q 'Dry run complete' "$W/dry"; then
    ok "dry run exits 0"
else
    fail "dry run: rc=$RC out=[$(tr '\n' ' ' < "$W/dry")]"
fi
if grep -q 'would install fzf' "$W/dry" \
   && grep -q 'would install webtorrent-cli with npm' "$W/dry" \
   && grep -q 'would install bin/ and lib/' "$W/dry"; then
    ok "dry run reports the dependency and package steps"
else
    fail "dry run plan is incomplete: $(tr '\n' ' ' < "$W/dry")"
fi
if [ ! -e "$W/home/.sail" ] && [ ! -e "$W/home/.local/bin/sail" ] \
   && [ ! -e "$W/home/Downloads/torrents" ]; then
    ok "dry run installed nothing"
else
    fail "dry run created files"
fi
if cmp -s "$W/home/.zshrc" "$W/zshrc.before"; then
    ok "dry run left the startup file alone"
else
    fail "dry run modified ~/.zshrc"
fi

# --- the webtorrent step, with npm, node and brew stood in ------------------
mkdir -p "$W/npm/bin" "$W/npm/root/webtorrent-cli/node_modules/node-datachannel"
cat > "$W/npm/bin/npm" <<'EOF'
#!/bin/sh
[ "$1" = root ] && { echo "$NPM_ROOT"; exit 0; }
echo "npm $* [$(basename "$PWD")]" >> "$LOG"
EOF
printf '#!/bin/sh\nexit 0\n' > "$W/npm/bin/node"
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '#!/bin/sh\necho "brew $*" >> "$LOG"\nexit 1\n' > "$W/npm/bin/brew"
chmod +x "$W/npm/bin/"*

run_step() {  # runs install.sh's install_webtorrent; commands land in $W/log
    : > "$W/log"
    LOG="$W/log" NPM_ROOT="$W/npm/root" PATH="$W/npm/bin:/usr/bin:/bin" bash -c '
        set -euo pipefail
        DRY_RUN=0
        say() { :; }
        err() { echo "$*" >&2; exit 1; }
        install_formula() { brew install "$1"; }
        eval "$(awk "/^install_webtorrent/ { on = 1 } on; on && /^}/ { exit }" install.sh)"
        install_webtorrent
    ' >"$W/step.out" 2>&1
}

run_step || true
if grep -q '^npm install -g --ignore-scripts webtorrent-cli ' "$W/log" \
   && grep -q '^npm run install \[node-datachannel\]$' "$W/log" \
   && ! grep -q '^brew' "$W/log"; then
    ok "installs from npm and builds node-datachannel"
else
    fail "webtorrent step ran: [$(tr '\n' '|' < "$W/log")]"
fi

printf '#!/bin/sh\nexit 0\n' > "$W/npm/bin/webtorrent"
chmod +x "$W/npm/bin/webtorrent"
if run_step && [ ! -s "$W/log" ]; then
    ok "a working webtorrent is left alone"
else
    fail "working webtorrent: ran [$(tr '\n' '|' < "$W/log")]"
fi

# --- the one-line install: piped, no checkout on disk ----------------------
# curl is a stand-in that serves this tree as the archive of a tag
P="$(mktemp -d)"
mkdir -p "$P/bin" "$P/src/sail-9.9.9" "$P/home"
cp -R bin lib completions install.sh uninstall.sh "$P/src/sail-9.9.9/"
tar -czf "$P/sail.tgz" -C "$P/src" sail-9.9.9
cat > "$P/bin/curl" <<'CURL'
#!/bin/bash
case "$*" in *refs/heads/*) exit 22 ;; esac
while [ $# -gt 0 ]; do
    if [ "$1" = "-o" ]; then cp "$SAIL_TEST_TGZ" "$2"; exit; fi
    shift
done
exit 1
CURL
chmod +x "$P/bin/curl"
SUM="$(shasum -a 256 "$P/sail.tgz" | awk '{print $1}')"
piped() {  # $1 = expected checksum; output in $P/out, status in rc
    rc=0
    (cd "$P" && HOME="$P/home" PATH="$P/bin:$PATH" SAIL_TEST_TGZ="$P/sail.tgz" \
        SAIL_REF=v9.9.9 SAIL_TARBALL_SHA256="$1" \
        bash -s -- --dry-run) < install.sh > "$P/out" 2>&1 || rc=$?
}
piped "$SUM"
if [ "$rc" -eq 0 ] && grep -q 'Checksum verified' "$P/out" && grep -q 'Dry run complete' "$P/out"; then
    ok "piped install unpacks the archive and runs the installer"
else
    fail "piped install: rc=$rc out=[$(tail -3 "$P/out")]"
fi
piped 0000
if [ "$rc" -ne 0 ] && grep -q 'checksum mismatch' "$P/out" && ! grep -q 'Dry run' "$P/out"; then
    ok "piped install stops on a wrong checksum"
else
    fail "wrong checksum: rc=$rc out=[$(tail -3 "$P/out")]"
fi
rm -rf "$P"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
