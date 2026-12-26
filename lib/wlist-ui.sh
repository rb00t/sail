#!/usr/bin/env bash
# wlist-ui.sh — the `sail wlist [query]` picker.
#
# Sourced by bin/sail (wlist storage lives in lib/wlist.sh). Sets SEL_TITLE
# and MAGNET for the caller when an entry is launched; returns 1 when the
# list is empty or the user quits. Globals used: WORK, BLD, DIM, RST.

sail_wlist_ui() {
    local WQUERY="$1" NOTICE="" ROWS OUT PICK_KEY LINE PLAIN WID WLOOK
    local WTITLE WMAGNET WPOS=1 rc

    if [ ! -s "$(wlist_file)" ]; then
        printf '  watchlist is empty — search something and press %sctrl-x%s to add it\n' \
            "$BLD" "$RST"
        return 1
    fi

    # the empty case above is answered without a picker; everything below needs
    # one, and a missing fzf must not look like "user cancelled"
    command -v fzf >/dev/null 2>&1 || {
        printf '  %ssail needs fzf%s for the watchlist picker\n' "${BLD:-}" "${RST:-}" >&2
        printf '  %sinstall it with: brew install fzf%s\n' "${CYN:-}" "${RST:-}" >&2
        # 2, not 1: the caller treats 1 as "user cancelled" and exits 0
        return 2
    }

    while :; do
        cp "$(wlist_file)" "$WORK/wlist_rows"
        # display newest first (the file stores newest last); the leading
        # number is the row's line number in wlist_rows, which
        # wlist_lookup turns back into title + magnet at launch time.
        # now comes in via -v because macOS's stock awk has no systime()
        ROWS="$(awk -F'\t' -v D="$DIM" -v B="$BLD" -v R="$RST" -v now="$(date +%s)" '
            function agestr(s,   d) {
                d = now - s; if (d < 0) d = 0
                if (d < 60)      return "just now"
                if (d < 3600)    return int(d / 60) "m ago"
                if (d < 86400)   return int(d / 3600) "h ago"
                if (d < 2592000) return int(d / 86400) "d ago"
                return int(d / 2592000) "mo ago"
            }
            { printf "%d\t%s%-9s%s %s%s%s\n", NR, D, agestr($3), R, B, $1, R }' \
            "$WORK/wlist_rows" | sort -t "$(printf '\t')" -k1,1nr)"
        if [ -z "$ROWS" ]; then
            printf '  watchlist is empty\n'
            return 1
        fi
        printf '%s\n' "$ROWS" > "$WORK/wlist_picker"
        rc=0
        OUT="$(fzf --ansi --expect=ctrl-x --print-query \
              --bind="load:pos($WPOS)" \
              --delimiter='\t' --with-nth=2,3 \
              --query="$WQUERY" \
              --header="$(picker_header 'saved     title' \
                  'enter: launch  ctrl-x: remove  esc: quit' "$NOTICE")" \
              --header-first --reverse --height=90% --tabstop=1 \
              --border=rounded --margin=1,2 < "$WORK/wlist_picker")" || rc=$?
        # 1 = the filter matches nothing: stay in the list
        case "$rc" in 0|1) ;; *) return 1 ;; esac
        WQUERY="$(printf '%s\n' "$OUT" | sed -n '1p')"
        PICK_KEY="$(printf '%s\n' "$OUT" | sed -n '2p')"
        LINE="$(printf '%s\n' "$OUT" | sed -n '3p')"
        [ -n "$LINE" ] || continue
        PLAIN="$(printf '%s' "$LINE" | sed $'s/\x1b\\[[0-9;]*m//g')"
        WID="$(printf '%s\n' "$PLAIN" | cut -f1)"
        WLOOK="$(wlist_lookup "$WORK/wlist_rows" "$WID" || true)"
        WTITLE="${WLOOK%%$'\t'*}"
        WMAGNET="${WLOOK#*$'\t'}"
        if [ "$PICK_KEY" = "ctrl-x" ] && [ -n "$WTITLE" ]; then
            # the next entry moves up into this position
            WPOS="$(picker_pos "$WORK/wlist_picker" "$WQUERY" "$WID" --with-nth=2,3)"
            if wlist_remove "$WMAGNET"; then
                NOTICE=$'\n\n'"  removed from watchlist: $WTITLE"
            else
                NOTICE=$'\n\n'"  couldn't remove: $WTITLE"
            fi
            continue
        fi
        break
    done

    [ -n "$WTITLE" ] && [ -n "$WMAGNET" ] || return 1
    # shellcheck disable=SC2034  # both are read by bin/sail
    SEL_TITLE="$WTITLE"
    # shellcheck disable=SC2034
    MAGNET="$WMAGNET"
    return 0
}
