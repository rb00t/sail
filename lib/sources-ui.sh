#!/usr/bin/env bash
# sources-ui.sh — the `sail sources` tick-list.
#
# With fzf and a terminal it is the same multi-select picker the file list
# uses; otherwise (piped input, no fzf) a numbered list that reads commands.
#
# Sourced by bin/sail. Which sources count as enabled comes from
# `search.py --enabled`, the same parser searches use — so a trailing
# space, a comment, or a missing file can never make the UI disagree with
# what a search actually does. Saving is atomic: a temp file is renamed
# over the config, so an interrupt can't leave a truncated (authoritative)
# source list behind.

# glyphs come from bin/sail's palette block; these defaults keep the file
# usable when sourced on its own (its tests do that)
: "${G_TL:=╭}" "${G_TR:=╮}" "${G_BL:=╰}" "${G_BR:=╯}" "${G_H:=─}" "${G_V:=│}"

# write the ticked names (NAMES/ON, see sail_sources_ui) over the config
sources_save() {  # $1 = config path
    local i tmp="$1.tmp.$$"
    for i in "${!NAMES[@]}"; do
        if [ "${ON[$i]}" = 1 ]; then printf '%s\n' "${NAMES[$i]}"; fi
    done > "$tmp"
    mv "$tmp" "$1"
    printf '\n  saved %s%s%s\n' "$BLD" "$1" "$RST"
}

# the fzf version. Works on sail_sources_ui's NAMES/DESCS/ON arrays.
sources_pick() {  # $1 = config path, $2 = name column width
    local i out rc=0 ticked start="" now changed=0 en=0 mark="$G_CHECK"
    [ "${UNI:-1}" = 1 ] || mark='*'
    for i in "${!NAMES[@]}"; do
        if [ "${ON[$i]}" = 1 ]; then start+="pos($((i + 1)))+select+"; fi
    done
    # enter with nothing ticked makes fzf return the highlighted row, which is
    # not what "none" means — so the number of ticks is recorded separately
    rm -f "$WORK/ticked"
    # shellcheck disable=SC2016  # expanded by the shell fzf starts
    out="$(for i in "${!NAMES[@]}"; do
            printf '%s\t %-*s\t%s%s%s\n' "${NAMES[$i]}" "$2" "${NAMES[$i]}" \
                "$DIM" "${DESCS[$i]}" "$RST"
        done | SAIL_TICKED="$WORK/ticked" fzf --ansi --multi --sync \
            --bind="load:${start}pos(1)" \
            --bind='ctrl-a:select-all,ctrl-d:deselect-all' \
            --bind='enter:execute-silent(printf %s "$FZF_SELECT_COUNT" > "$SAIL_TICKED")+accept' \
            --delimiter='\t' --with-nth=2,3 --marker="$mark" --tabstop=1 \
            --header="$(picker_header 'sources used by every search' \
                'tab: toggle  ctrl-a: all  ctrl-d: none  enter: save  esc: cancel')" \
            --header-first --reverse --height=90% \
            --border=rounded --margin=1,2)" || rc=$?
    if [ "$rc" -gt 1 ] || [ ! -e "$WORK/ticked" ]; then
        printf '  (not saved)\n'
        return 0
    fi
    ticked="$(cat "$WORK/ticked")"
    out="$(printf '%s\n' "$out" | cut -f1)"
    [ "$ticked" = 0 ] && out=""
    for i in "${!NAMES[@]}"; do
        now=0
        if printf '%s\n' "$out" | grep -qxF "${NAMES[$i]}"; then now=1; en=$((en + 1)); fi
        if [ "$now" != "${ON[$i]}" ]; then ON[i]="$now"; changed=1; fi
    done
    if [ "$changed" = 0 ]; then
        printf '\n  nothing changed\n'
    else
        sources_save "$1"
    fi
    if [ "$en" = 0 ]; then
        printf '  %sno sources enabled: searches will find nothing%s\n' "$YLW" "$RST"
    else
        printf '  %s%d of %d enabled%s\n' "$DIM" "$en" "${#NAMES[@]}" "$RST"
    fi
}

# sail_sources_ui <config-path>
sail_sources_ui() {
    local CONF="$1"
    local -a NAMES=() DESCS=() ON=()
    local DIRTY=0 SNOTE="" name desc _def enabled_names
    local NAMEW DESCW ROWW BAD n

    mkdir -p "$(dirname "$CONF")"

    python3 "$LIB_DIR/search.py" --list-sources > "$WORK/source-list" || return 1
    if [ ! -s "$WORK/source-list" ]; then
        printf '  could not list sources (is search.py intact?)\n' >&2
        return 1
    fi
    python3 "$LIB_DIR/search.py" --enabled > "$WORK/source-on" || return 1
    enabled_names=" $(tr '\n' ' ' < "$WORK/source-on") "

    while IFS=$'\t' read -r name desc _def; do
        NAMES+=("$name"); DESCS+=("$desc")
        case "$enabled_names" in
            *" $name "*) ON+=(1) ;;
            *) ON+=(0) ;;
        esac
    done < "$WORK/source-list"

    # column widths come from the data, not a hardcoded %-32s — tcsv's
    # description is 37 chars and overflowed the old fixed column
    NAMEW="$(printf '%s\n' "${NAMES[@]}" | awk '{ if (length($0) > m) m = length($0) } END { printf "%d", m }')"
    DESCW="$(printf '%s\n' "${DESCS[@]}" | awk '{ if (length($0) > m) m = length($0) } END { printf "%d", m }')"
    ROWW=$((NAMEW + 1 + DESCW))

    if [ -t 0 ] && command -v fzf >/dev/null 2>&1; then
        sources_pick "$CONF" "$NAMEW"
        return
    fi

    # one content row: "  │ <colored text> <pad> │". Width is measured by
    # wc -m (chars, locale-aware) on the escape-stripped text — awk's
    # length() is byte-based on stock macOS and would misplace the right
    # edge whenever the content holds a multibyte char like the title's —
    boxline() {
        local ln vis pad
        while IFS= read -r ln; do
            vis="$(printf '%s' "$ln" | sed $'s/\x1b\\[[0-9;]*m//g' \
                | LC_ALL="$UTF8_LOCALE" wc -m | tr -d ' ')"
            pad=$((ROWW + 12 - vis))
            [ "$pad" -ge 0 ] || pad=0
            printf '  %s %s%*s%s\033[K\n' "$G_V" "$ln" "$pad" "" "$G_V"
        done <<< "$1"
    }

    draw() {
        local i en=0 note=""
        for i in "${!NAMES[@]}"; do
            [ "${ON[$i]}" = 1 ] && en=$((en + 1))
        done
        [ "$DIRTY" = 1 ] && note=" ${YLW}· unsaved${RST}"
        # home, not clear: the screen is repainted line by line so the shell's
        # scrollback survives, and \033[J drops anything a taller frame left
        printf '\033[H'
        printf '  %s%s' "$G_TL" "$G_H"
        for ((i = 0; i < ROWW + 12; i++)); do printf '%s' "$G_H"; done
        printf '%s\033[K\n' "$G_TR"
        boxline "$(printf '%ssources%s — used by every search %s%d/%d enabled%s%s' \
            "$BLD" "$RST" "$DIM" "$en" "${#NAMES[@]}" "$RST" "$note")"
        boxline ""
        for i in "${!NAMES[@]}"; do
            if [ "${ON[$i]}" = 1 ]; then
                boxline "$(printf '%s%-2s%s %s[x]%s %-*s %s%s%s' \
                    "$DIM" "$((i + 1))" "$RST" "$GRN" "$RST" \
                    "$NAMEW" "${NAMES[$i]}" "" "${DESCS[$i]}" "$RST")"
            else
                boxline "$(printf '%s%-2s%s %s[ ]%s %-*s %s%s%s' \
                    "$DIM" "$((i + 1))" "$RST" "$DIM" "$RST" \
                    "$NAMEW" "${NAMES[$i]}" "$DIM" "${DESCS[$i]}" "$RST")"
            fi
        done
        boxline ""
        boxline "$(printf 'toggle: number (e.g. %s1 3%s)   %sa%s all   %sx%s none' \
            "$BLD" "$RST" "$BLD" "$RST" "$BLD" "$RST")"
        boxline "$(printf '%ss%s save   %sq%s quit' "$BLD" "$RST" "$BLD" "$RST")$SNOTE"
        printf '  %s%s' "$G_BL" "$G_H"
        for ((i = 0; i < ROWW + 12; i++)); do printf '%s' "$G_H"; done
        printf '%s\033[K\n\n  > \033[K\033[J' "$G_BR"
    }

    toggle() {
        local n="$1" i
        case "$n" in
            ''|*[!0-9]*) return 1 ;;
        esac
        i=$((n - 1))
        if [ "$i" -ge 0 ] && [ "$i" -lt "${#NAMES[@]}" ]; then
            if [ "${ON[$i]}" = 1 ]; then ON[i]=0; else ON[i]=1; fi
            DIRTY=1
            return 0
        fi
        return 1
    }

    while draw && read -r -a tokens; do
        case "${tokens[0]:-}" in
            s|S)
                if [ "$DIRTY" = 1 ]; then
                    sources_save "$CONF"
                else
                    printf '\n  nothing changed\n'
                fi
                return 0
                ;;
            q|Q) printf '\n  (not saved)\n'; return 0 ;;
            a|A) for i in "${!NAMES[@]}"; do ON[i]=1; done; DIRTY=1; SNOTE="" ;;
            x|X) for i in "${!NAMES[@]}"; do ON[i]=0; done; DIRTY=1; SNOTE="" ;;
            *)
                BAD=""
                for n in "${tokens[@]+"${tokens[@]}"}"; do
                    if ! toggle "$n"; then
                        [ -n "$BAD" ] && BAD="$BAD "
                        BAD="$BAD$n"
                    fi
                done
                # silent no-op on bad input read as ignored keypresses —
                # echo them back dim, like the pickers' NOTICE
                if [ -n "$BAD" ]; then
                    SNOTE=$'\n'"unknown: $BAD"
                else
                    SNOTE=""
                fi ;;
        esac
    done
    return 0
}
