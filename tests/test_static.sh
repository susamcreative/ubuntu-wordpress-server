#!/usr/bin/env bash
# What can be checked without running anything.
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$ROOT/tests/lib/assert.sh"
cd "$ROOT" || exit 1

for f in apps/*.sh; do
    assert_allows "$f: can be started" test -x "$f"
    assert_contains "$(bash "$f" --help 2>&1)" "$(basename "$f")" "$f: explains itself with --help"
done
for f in apps/*.sh apps/lib/*.sh tests/*.sh tests/lib/*.sh; do assert_allows "$f: no syntax errors" bash -n "$f"; done
if command -v shellcheck >/dev/null; then assert_allows "shellcheck finds no errors" shellcheck -S error apps/*.sh apps/lib/*.sh; fi
for f in apps/lib/*.php; do assert_allows "$f: no syntax errors" php -l "$f"; done

assert_eq "" "$(grep -rln 'DROP DATABASE' apps | grep -v '^apps/lib/guards.sh$')" "only guards.sh drops databases"
assert_eq "" "$(grep -rnE 'rm -rf .*(DOC_ROOT|folder|WEB_ROOT)' apps | grep -v '^apps/lib/guards.sh:')" "only guards.sh deletes a site's folder"

# The examples are the only description of the settings, so none may be missing.
source apps/lib/registry.sh
for k in "${REGISTRY_FIELDS[@]}"; do assert_grep "^$k=" apps/sites.d/example.com.conf.example "the record example explains $k"; done
for k in $(grep -ohE '^: "\$\{(WEBHOOK_URL|[A-Z]+_(WARN|CRIT)_[A-Z]+|ALERT_THROTTLE_HOURS|BACKUP_RETENTION_[A-Z]+|WORDFENCE_API_TOKEN|SECURITY_[A-Z_]*(HOURS|DAYS|NONLIVE))' apps/*.sh | sed 's/.*{//' | sort -u); do
    assert_grep "^$k=" apps/server.conf.example "the settings example explains $k"
done

# The logs: nginx has to be told to use the new files, or it goes on writing to the old ones.
assert_grep 'kill -USR1' apps/templates/logrotate.conf "nginx reopens its logs after a rotation"

# Links in the guides
missing="$(grep -ohE '\]\([^)#h][^)#]*' docs/*.md | sed 's/^](//; s/%20/ /g' | sort -u | while IFS= read -r f; do [ -e "docs/$f" ] || echo "$f"; done)"
assert_eq "" "$missing" "every link in the guides leads to a file"
