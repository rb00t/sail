#!/usr/bin/env bash
# preview.sh — the details pane under the results picker. fzf runs it for the
# highlighted row.
#
# usage: preview.sh <row-id>
#   SAIL_ROWS names the results file (search.py's TSV). The title is printed
#   whole: the list has to cut it, and the end is where releases differ.
set -euo pipefail

awk -F'\t' -v id="${1:-}" '$1 == id {
    printf "\033[1m%s\033[0m\n\n", $5
    printf "%s seeders   %s   from %s", $2, $3, $4
    if ($6 != "?") printf "   added %s", $6
    printf "\n"
    if ($7 ~ /^FETCH:/) print "\033[2mlink is looked up when you open or save it\033[0m"
    exit
}' "$SAIL_ROWS"
