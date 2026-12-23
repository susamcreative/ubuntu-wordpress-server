#!/usr/bin/env bash
#
# run.sh — run the tests, four files at a time
#
# USAGE:  tests/run.sh [file ...]
#
# They need bash, PHP and MariaDB or MySQL. The database is one of their own in a temporary
# folder. Nothing on this computer is changed.
#
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
[ $# -gt 0 ] || set -- test_*.sh
export OUT_DIR; OUT_DIR="$(mktemp -d)" || exit 1; trap 'rm -rf "$OUT_DIR"' EXIT
printf '%s\0' "$@" | xargs -0 -n1 -P4 bash -c 'f=$(basename "$0"); if bash "$f" > "$OUT_DIR/$f" 2>&1; then echo "passed  $f  $(tail -1 "$OUT_DIR/$f")"; else echo "FAILED  $f"; grep -A3 FAIL "$OUT_DIR/$f" || tail -5 "$OUT_DIR/$f"; touch "$OUT_DIR/failed"; fi'
[ ! -e "$OUT_DIR/failed" ]
