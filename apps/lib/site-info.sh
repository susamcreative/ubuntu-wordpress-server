#!/usr/bin/env bash
#
# site-info.sh — facts about a site, for list-sites.sh and health-check.sh
#

# Every site: the registered ones, and any other WordPress directly under www/.
all_sites() {
    { registry_list; find_wpconfigs -mindepth 2 -maxdepth 2 | while IFS= read -r f; do basename "$(dirname "$f")"; done; } | sort -u
}

site_folder() { local dir; dir="$(registry_field "$1" DOC_ROOT)"; printf '%s\n' "${dir:-${WEB_ROOT}/$1}"; }

# Does the home page work, over HTTPS when the site has it, and after any redirects? 401 is a
# site behind a login: it answers, so it is up.
site_is_up() {      # <domain>
    local scheme=http; ! as_root grep -qs '^[[:space:]]*ssl_certificate ' "${NGINX_AVAILABLE}/$1.conf" || scheme=https
    case "$(curl -sL -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 20 "$scheme://$1/")" in 200|401) return 0 ;; *) return 1 ;; esac
}

# Days until the certificate that nginx uses for the site expires, rounded down, so an
# expired one is negative. Nothing for a site without HTTPS.
cert_days() {       # <domain>
    local file end left
    file="$(as_root awk '$1 == "ssl_certificate" {sub(/;$/, "", $2); print $2; exit}' "${NGINX_AVAILABLE}/$1.conf" 2>/dev/null)"
    [ -n "$file" ] || return 0
    end="$(as_root openssl x509 -in "$file" -noout -enddate -dateopt iso_8601 2>/dev/null)" || return 0
    left=$(( $(date -d "${end#*=}" +%s) - $(date +%s) ))
    if [ "$left" -lt 0 ]; then left=$((left - 86399)); fi
    echo $((left / 86400))
}

# Hours since the newest file with this ending was written. Nothing when there is none.
newest_age() {      # <folder> <ending>
    local f; f="$(as_root ls -1t "$1" 2>/dev/null | grep -m1 "$2\$")"
    [ -z "$f" ] || echo $(( ($(date +%s) - $(as_root date -r "$1/$f" +%s)) / 3600 ))
}
backup_age() { newest_age "${BACKUP_ROOT}/$1" .tar.gz; }        # <domain>

# Errors that nginx and PHP logged for the site in the last 24 hours.
error_count() {     # <domain>
    awk -v since="$(date -d '24 hours ago' '+%Y/%m/%d %H:%M:%S')" '($1 " " $2) >= since {n++} END {print n+0}' "${LOGS_ROOT}/$1.error.log" 2>/dev/null || echo 0
}

object_cache_answers() { [ "$(valkey-cli ping 2>/dev/null)" = PONG ]; }
