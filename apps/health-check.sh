#!/usr/bin/env bash
#
# health-check.sh — is everything on this server all right?
#
# Checks the server (disk, nginx, database, PHP, object cache, certificate renewal, backup
# job, security scan) and every site (does it answer, certificate, backup, errors, database,
# record). Problems go to WEBHOOK_URL too, when it is set in server.conf.
#
# USAGE:  sudo ./apps/health-check.sh [--quiet] [--force]
#
#   --quiet   Show only problems (for cron)
#   --force   Send the webhook even when there is nothing new
#
# A problem is sent when it is new or got worse, and again every ALERT_THROTTLE_HOURS while
# it lasts. It counts as sent once the receiver accepted it.
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"

: "${WEBHOOK_URL:=}"
: "${DISK_WARN_THRESHOLD:=80}"
: "${DISK_CRIT_THRESHOLD:=90}"
: "${SSL_WARN_DAYS:=14}"
: "${SSL_CRIT_DAYS:=7}"
: "${ERROR_WARN_COUNT:=10}"
: "${ERROR_CRIT_COUNT:=50}"
: "${ALERT_THROTTLE_HOURS:=24}"
: "${ALERT_STATE:=${LOGS_ROOT}/.health-check-alerts}"
: "${CERTBOT_LOGS:=/var/log/letsencrypt}"
QUIET=''
PROBLEMS=''         # one "severity|category|what|message|what to do" per line

ok() { [ -n "$QUIET" ] || success "$1"; }

problem() {         # <warning|critical> <category> <what> <message> <what to do>
    PROBLEMS+="$1|$2|$3|${4//|/ }|${5//|/ }"$'\n'
    printf '  %s%s: %s%s\n      %s\n' "$([ "$1" = critical ] && printf '%s✗ ' "$C_RED" || printf '%s⚠ ' "$C_YELLOW")" "$3" "$4" "$C_NC" "$5"
}

# warning or critical when a number reaches one of the limits, otherwise nothing.
level() { if [ "$1" -ge "$3" ]; then echo critical; elif [ "$1" -ge "$2" ]; then echo warning; fi; }     # <number> <warn> <crit>

check_server() {
    local used disk l service php age n
    while read -r used disk; do
        l="$(level "$used" "$DISK_WARN_THRESHOLD" "$DISK_CRIT_THRESHOLD")"
        if [ -n "$l" ]; then problem "$l" disk "disk $disk" "${used}% full" "Find what grew: sudo du -xh --max-depth=2 $disk | sort -h | tail -20"; else ok "disk $disk: ${used}% full"; fi
    done < <(df -P / /var "$APP_HOME" | awk 'NR > 1 && !seen[$6]++ {print $5+0, $6}')

    # The PHP versions that sites use
    php="$(ls "$PHP_ETC"/*/fpm/pool.d/wp-*.conf 2>/dev/null | sed -E 's#.*/([0-9.]+)/fpm/.*#php\1-fpm#' | sort -u)"
    for service in nginx mariadb $php; do
        if systemctl is-active --quiet "$service"; then ok "$service: running"
        else problem critical service "$service" "not running" "sudo systemctl start $service, then: sudo journalctl -u $service -n 50"; fi
    done
    as_root nginx -t >/dev/null 2>&1 || problem critical service "nginx configuration" "has an error, so nginx cannot reload" "sudo nginx -t"
    if as_root test -f "$CACHE_ACL"; then
        if object_cache_answers; then ok "object cache: running"; else problem warning service "object cache" "does not answer" "sudo systemctl restart valkey-server"; fi
    fi

    n="$(as_root find "$CERTBOT_LOGS" -name 'letsencrypt.log*' -mtime -7 -exec cat {} + 2>/dev/null | grep -c 'Failed to renew certificate')"
    if [ "$n" -gt 0 ]; then problem critical certificates "certificate renewal" "failed $n times in the last week" "sudo certbot renew --dry-run"; else ok "certificate renewal: no failures"; fi

    # Every run of backup.sh writes a copy of the records, so its age shows the last run.
    age="$(newest_age "${BACKUP_ROOT}/registry" .tar.gz)"
    if [ -n "$age" ] && [ "$age" -gt 30 ]; then problem critical backup "backup job" "has not run for $age hours" "cat /etc/cron.d/wordpress-server"; elif [ -n "$age" ]; then ok "backup job: ran $age hours ago"; fi
    age="$(newest_age "${LOGS_ROOT}/security-reports" .json)"
    if [ -n "$age" ] && [ "$age" -gt 48 ]; then problem warning security "security scan" "has not run for $age hours" "cat /etc/cron.d/wordpress-server"; elif [ -n "$age" ]; then ok "security scan: ran $age hours ago"; fi
}

check_site() {          # <domain>
    local d=$1 days n l freq limit age
    if site_is_up "$d"; then ok "$d: answers"; else problem critical site "$d" "does not answer" "Look at ${LOGS_ROOT}/$d.error.log"; fi

    days="$(cert_days "$d")"
    if [ -n "$days" ]; then
        if [ "$days" -lt 0 ]; then problem critical certificates "$d" "the certificate has expired: visitors see a warning" "sudo certbot renew --cert-name $d"
        elif [ "$days" -le "$SSL_WARN_DAYS" ]; then problem "$([ "$days" -le "$SSL_CRIT_DAYS" ] && echo critical || echo warning)" certificates "$d" "the certificate expires in $days days" "sudo certbot renew --cert-name $d"
        else ok "$d: certificate valid for $days days"; fi
    fi

    freq="$(registry_field "$d" BACKUP_FREQ)"
    case "$freq" in daily) limit=36 ;; weekly) limit=192 ;; monthly) limit=792 ;; *) limit='' ;; esac
    if [ -n "$limit" ]; then
        n="$(backup_age "$d")"; age=$(( ($(date +%s) - $(date -d "$(registry_field "$d" CREATED)" +%s 2>/dev/null || echo 0)) / 3600 ))
        if [ -n "$n" ] && [ "$n" -le "$limit" ]; then ok "$d: last backup $((n / 24)) days ago"
        elif [ -n "$n" ]; then problem warning backup "$d" "the last backup is $((n / 24)) days old, and it should be $freq" "Look at ${LOGS_ROOT}/backup.log"
        elif [ "$age" -gt "$limit" ]; then problem critical backup "$d" "has never been backed up" "Look at ${LOGS_ROOT}/backup.log"; fi
    fi

    n="$(error_count "$d")"; l="$(level "$n" "$ERROR_WARN_COUNT" "$ERROR_CRIT_COUNT")"
    if [ -n "$l" ]; then problem "$l" errors "$d" "$n errors in the last 24 hours" "Look at ${LOGS_ROOT}/$d.error.log"; fi

    # This runs as root, so a database name goes to the client only when it is a plain one.
    if read_wpconfig "$(site_folder "$d")/wp-config.php" && is_valid_dbname "$WPC_DB_NAME" && [ "$WPC_DB_HOST" = localhost ]; then
        mysql_as "$WPC_DB_USER" "$WPC_DB_PASSWORD" --database="$WPC_DB_NAME" -e 'SELECT 1' >/dev/null 2>&1 \
            || problem critical database "$d" "cannot log in to its database" "Compare wp-config.php with the database user"
    fi
}

# --- alerts -------------------------------------------------------------------------

json() { local t=${1//\\/\\\\}; t=${t//\"/\\\"}; printf '"%s"' "${t//[$'\t\n\r']/ }"; }

send_alerts() {         # <force?>
    local severity category what message action id line sent was now due='' state='' issues='' n=0 worst=INFO
    now="$(date +%s)"
    while IFS='|' read -r severity category what message action; do
        [ -n "$severity" ] || continue
        n=$((n+1)); [ "$worst" = CRITICAL ] || worst="$(tr 'a-z' 'A-Z' <<<"$severity")"
        issues+="${issues:+,}{\"severity\":$(json "$severity"),\"category\":$(json "$category"),\"resource\":$(json "$what"),\"message\":$(json "$message"),\"action\":$(json "$action")}"
        id="$category/$what"; line="$(grep -F "$id|" "$ALERT_STATE" 2>/dev/null | head -1)"
        IFS='|' read -r _ sent was <<<"$line"
        if [ -z "$line" ] || { [ "$severity" = critical ] && [ "$was" = warning ]; } || [ $((now - sent)) -ge $((ALERT_THROTTLE_HOURS * 3600)) ]; then
            due+="$id|$now|$severity"$'\n'
        else state+="$line"$'\n'; fi
    done <<<"$PROBLEMS"
    if [ -n "$due$1" ]; then
        if printf '{"timestamp":"%s","hostname":%s,"level":"%s","summary":"%s problem(s)","issues":[%s]}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(json "$(hostname)")" "$worst" "$n" "$issues" \
            | curl -fsS --max-time 30 -H 'Content-Type: application/json' --data-binary @- "$WEBHOOK_URL" >/dev/null; then state+=$due
        else warning "the alert could not be delivered. The next run tries again"; fi
    fi
    # A problem that is gone is forgotten, so it is sent at once when it comes back.
    printf '%s' "$state" > "$ALERT_STATE"
}

main() {
    local force='' d severity what message
    while [ $# -gt 0 ]; do
        case "$1" in -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;; --quiet) QUIET=1 ;; --force) force=1 ;; *) error_exit "unknown option: $1 (see --help)" ;; esac
        shift
    done
    [ -n "$QUIET" ] || echo "Health of $(hostname), $(date '+%Y-%m-%d %H:%M')"
    check_server
    while IFS= read -r d <&3; do
        case "$(registry_field "$d" STATUS)" in creating|removing) ;; *) check_site "$d" ;; esac
    done 3< <(all_sites)
    while IFS='|' read -r severity what message <&3; do problem "$severity" record "$what" "$message" "docs/Managing Sites.md, The Records"; done 3< <(registry_problems)
    [ -z "$WEBHOOK_URL" ] || send_alerts "$force"
    [ -n "$PROBLEMS" ] || ok "no problems"
    [ -z "$PROBLEMS" ]
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
