#!/usr/bin/env bash
#
# list-sites.sh — what is on this server
#
# USAGE:
#   ./apps/list-sites.sh              # one line per site
#   ./apps/list-sites.sh <domain>     # everything about one site
#
# A site marked * has no record, so it gets no backups and no security scans. Below the table
# comes what the records and the server disagree about.
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"

size() { as_root du -sh "$1" 2>/dev/null | cut -f1; }
wp_version() { as_root sed -n "s/^\$wp_version = '\(.*\)';/\1/p" "$1/wp-includes/version.php" 2>/dev/null; }

# Ask a site's own database. DATABASE() stands for its name, so nothing that a site wrote in
# its wp-config.php becomes part of a query.
query() {       # <sql>
    is_valid_dbname "$WPC_DB_NAME" && mysql_as "$WPC_DB_USER" "$WPC_DB_PASSWORD" --database="$WPC_DB_NAME" -NBe "$1" 2>/dev/null || echo '?'
}
database_size() { query "SELECT CONCAT(ROUND(COALESCE(SUM(data_length + index_length), 0) / 1048576), 'M') FROM information_schema.TABLES WHERE table_schema = DATABASE()"; }

backup_text() {     # <domain>
    local freq age; freq="$(registry_field "$1" BACKUP_FREQ)"; age="$(backup_age "$1")"
    echo "${freq:-none}/$([ -n "$age" ] && echo "$((age / 24))d" || echo -)"
}

show_table() {
    local d folder days star row='%-32s %-5s %-6s %-6s %-8s %-6s %-12s %s\n'
    printf "$row" Site Up Files Data WordPress HTTPS Backup Errors
    while IFS= read -r d; do
        folder="$(site_folder "$d")"; days="$(cert_days "$d")"; star=''; registry_exists "$d" || star=' *'
        read_wpconfig "$folder/wp-config.php"
        printf "$row" "$d$star" "$(site_is_up "$d" && echo yes || echo NO)" "$(size "$folder")" "$(database_size)" "$(wp_version "$folder")" "${days:+${days}d}" "$(backup_text "$d")" "$(error_count "$d")"
    done < <(all_sites)
    registry_problems | while IFS='|' read -r _ what message; do warning "$what: $message"; done
}

show_one() {        # <domain>
    local d=$1 folder conf="${NGINX_AVAILABLE}/$1.conf" log="${LOGS_ROOT}/$1.access.log" today days
    folder="$(site_folder "$d")"; today="$(LC_ALL=C date '+%d/%b/%Y')"; days="$(cert_days "$d")"
    read_wpconfig "$folder/wp-config.php" || error_exit "no WordPress in $folder"
    line() { printf '  %-16s %s\n' "$1" "$2"; }
    echo "$d"
    line "Answers"      "$(site_is_up "$d" && echo yes || echo NO)"
    line "Certificate"  "${days:-none}${days:+ days left}"
    line "WordPress"    "$(wp_version "$folder")"
    line "PHP"          "$(ls "$PHP_ETC"/*/fpm/pool.d/"$(registry_field "$d" SITE_USER).conf" 2>/dev/null | sed "s#$PHP_ETC/##; s#/.*##")"
    line "Plugins"      "$(as_root find "$folder/wp-content/plugins" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')"
    line "Files"        "$folder ($(size "$folder"))"
    line "Database"     "$WPC_DB_NAME ($(database_size))"
    line "System user"  "$(registry_field "$d" SITE_USER)"
    line "Page cache"   "$(as_root grep -q '^[[:space:]]*fastcgi_cache ' "$conf" 2>/dev/null && echo on || echo off)"
    line "Object cache" "$(object_cache_answers && echo running || echo "not running")"
    line "Backups"      "$(backup_text "$d"), $(as_root find "${BACKUP_ROOT}/$d" -maxdepth 1 -name '*.tar.gz' 2>/dev/null | wc -l | tr -d ' ') archives, $(size "${BACKUP_ROOT}/$d")"
    line "Today"        "$(grep -cF "$today" "$log" 2>/dev/null) requests, $(grep -F "$today" "$log" 2>/dev/null | grep -c '" 404 ') not found, $(grep -F "$today" "$log" 2>/dev/null | grep -cE '" 5[0-9][0-9] ') server errors"
    line "Errors (24h)" "$(error_count "$d")"
    is_valid_dbname "$WPC_TABLE_PREFIX" && [ "$(query "SELECT COUNT(*) FROM \`${WPC_TABLE_PREFIX}users\` WHERE user_login = 'admin'")" = 1 ] && warning "there is a user named admin, the name that bots try first"
    return 0
}

main() {
    case "${1:-}" in
        -h|--help) show_help "${BASH_SOURCE[0]}" ;;
        '') refuse_root; show_table ;;
        *) refuse_root; is_valid_domain "$1" || error_exit "not a valid domain: $1"; show_one "$1" ;;
    esac
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
