#!/usr/bin/env bash
#
# assert.sh — the checks that the tests use. A test file loads it and calls them; the summary
# and the exit code follow by themselves.
#

_total=0 _failed=0
pass() { _total=$((_total+1)); printf '    ok    %s\n' "$1"; }
fail() { _total=$((_total+1)); _failed=$((_failed+1)); printf '    FAIL  %s\n' "$1"; }

assert_eq()           { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3: expected [$1], got [$2]"; fi; }        # <expected> <actual> <label>
assert_ne()           { if [ "$1" != "$2" ]; then pass "$3"; else fail "$3: got [$2]"; fi; }
assert_contains()     { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3: '$2' is not in [$1]" ;; esac; }           # <text> <part> <label>
assert_not_contains() { case "$1" in *"$2"*) fail "$3: '$2' is in it" ;; *) pass "$3" ;; esac; }
assert_file_present() { if [ -e "$1" ]; then pass "$2"; else fail "$2: $1 is missing"; fi; }                     # <path> <label>
assert_file_absent()  { if [ ! -e "$1" ]; then pass "$2"; else fail "$2: $1 is there"; fi; }
assert_grep()         { if grep -qE "$1" "$2" 2>/dev/null; then pass "$3"; else fail "$3: /$1/ is not in $2"; fi; }   # <pattern> <file> <label>
assert_allows()       { local l=$1; shift; if "$@" >/dev/null 2>&1; then pass "$l"; else fail "$l: failed: $*"; fi; }   # <label> <command>
assert_refuses()      { local l=$1; shift; if "$@" >/dev/null 2>&1; then fail "$l: succeeded: $*"; else pass "$l"; fi; }

_cleanup() { :; }       # tests/lib/server.sh replaces this
_finish() {
    _cleanup; printf '  %d of %d checks passed\n' "$((_total - _failed))" "$_total"
    if [ "$_total" -gt 0 ] && [ "$_failed" -eq 0 ]; then exit 0; else exit 1; fi
}
trap _finish EXIT
