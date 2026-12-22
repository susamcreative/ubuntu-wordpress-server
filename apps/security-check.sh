#!/usr/bin/env bash
#
# security-check.sh — read-only WordPress vulnerability and compromise scan.
#
# Fetches a current Wordfence Intelligence feed, inventories every registered
# WordPress site without loading WordPress, scans local compromise indicators,
# optionally verifies official checksums, writes a JSON report, and sends a
# throttled webhook. It never deletes, quarantines, repairs, or updates a site.
#
# USAGE:
#   ./apps/security-check.sh [--quick|--full] [--site DOMAIN] [--quiet]
#   ./apps/security-check.sh --update-only
#   ./apps/security-check.sh --offline [--quick|--full]
#
# OPTIONS:
#   --quick         Vulnerabilities plus high-confidence local indicators
#                   (default; suitable every 6 hours).
#   --full          Quick scan plus WordPress core and WordPress.org plugin
#                   checksum verification (suitable nightly).
#   --site DOMAIN   Scan one registered site.
#   --update-only   Refresh and validate vulnerability intelligence, then exit.
#   --offline       Never use the network; scan with validated cached data.
#   --quiet         Print the final summary and any immediate actions.
#   --force         Send the webhook even when the result is unchanged.
#   -h, --help      Show this help.
#
# CONFIGURATION (apps/server.conf):
#   WORDFENCE_API_TOKEN=""              Required for live vulnerability updates
#   SECURITY_WEBHOOK_URL=""             Defaults to WEBHOOK_URL
#   SECURITY_FETCH_INTERVAL_HOURS=24
#   SECURITY_FEED_MAX_AGE_HOURS=48
#   SECURITY_CHECKSUM_MAX_AGE_HOURS=168
#   SECURITY_WEBHOOK_THROTTLE_HOURS=24
#
# EXIT:
#   0  No actionable findings (NO_INDICATORS or ADVISORY)
#   1  Review, exposed, suspicious, or likely-compromised finding
#   2  Scan incomplete, configuration error, or intelligence unavailable
#
set -uo pipefail

case "${1:-}" in
    -h|--help)
        awk 'NR==1&&/^#!/{next} /^#/{sub(/^#[[:space:]]?/,"");print;next}{exit}' "$0"
        exit 0
        ;;
esac

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${SCRIPT_DIR}/lib/common.sh"
source "${SCRIPT_DIR}/lib/registry.sh"
require_lib 1
load_server_conf

SECURITY_HELPER="${SCRIPT_DIR}/lib/security-scan.php"
: "${WORDFENCE_API_URL:=https://www.wordfence.com/api/intelligence/v3/vulnerabilities/production}"
: "${WORDFENCE_API_TOKEN:=}"
: "${SECURITY_WEBHOOK_URL:=${WEBHOOK_URL:-}}"
: "${SECURITY_FETCH_INTERVAL_HOURS:=24}"
: "${SECURITY_FEED_MAX_AGE_HOURS:=48}"
: "${SECURITY_CHECKSUM_MAX_AGE_HOURS:=168}"
: "${SECURITY_WEBHOOK_THROTTLE_HOURS:=${ALERT_THROTTLE_HOURS:-24}}"
: "${SECURITY_CACHE_DIR:=${CACHE_ROOT}/security}"
: "${SECURITY_CHECKSUM_CACHE:=${SECURITY_CACHE_DIR}/checksums}"
: "${SECURITY_FEED_CACHE:=${SECURITY_CACHE_DIR}/wordfence-v3.json}"
: "${SECURITY_REPORT_DIR:=${LOGS_ROOT}/security-reports}"
: "${SECURITY_LOG_FILE:=${LOGS_ROOT}/security-check.log}"
: "${SECURITY_STATE_FILE:=${LOGS_ROOT}/.security-check-webhook}"
: "${SECURITY_LOCK_FILE:=/tmp/.wordpress-security-check.lock}"
: "${SECURITY_PHP_MEMORY_LIMIT:=1024M}"

MODE="quick"
SELECTED_SITE=""
UPDATE_ONLY=false
OFFLINE=false
QUIET=false
FORCE=false

usage_error() {
    printf 'ERROR: %s\n' "$1" >&2
    printf 'Usage: %s [--quick|--full] [--site DOMAIN] [--quiet] [--offline]\n' "$0" >&2
    exit 2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --quick) MODE="quick"; shift ;;
        --full) MODE="full"; shift ;;
        --site)
            [ $# -ge 2 ] || usage_error "--site requires a domain"
            SELECTED_SITE=$2
            shift 2
            ;;
        --update-only) UPDATE_ONLY=true; shift ;;
        --offline) OFFLINE=true; shift ;;
        --quiet) QUIET=true; shift ;;
        --force) FORCE=true; shift ;;
        -h|--help)
            awk 'NR==1&&/^#!/{next} /^#/{sub(/^#[[:space:]]?/,"");print;next}{exit}' "$0"
            exit 0
            ;;
        *) usage_error "Unknown option: $1" ;;
    esac
done

[ "$UPDATE_ONLY" = false ] || [ -z "$SELECTED_SITE" ] \
    || usage_error "--update-only cannot be combined with --site"
[ "$OFFLINE" = false ] || [ "$UPDATE_ONLY" = false ] \
    || usage_error "--offline cannot be combined with --update-only"
[ -z "$SELECTED_SITE" ] || is_valid_domain "$SELECTED_SITE" \
    || usage_error "Invalid domain: $SELECTED_SITE"

command -v php >/dev/null 2>&1 || usage_error "PHP CLI is required"
command -v curl >/dev/null 2>&1 || usage_error "curl is required"
[ -f "$SECURITY_HELPER" ] || usage_error "Missing helper: $SECURITY_HELPER"

mkdir -p "$SECURITY_CACHE_DIR" "$SECURITY_CHECKSUM_CACHE" "$SECURITY_REPORT_DIR" "$LOGS_ROOT" \
    || usage_error "Cannot create security cache/log directories"
chmod 700 "$SECURITY_CACHE_DIR" "$SECURITY_CHECKSUM_CACHE" 2>/dev/null || true

exec 8>"$SECURITY_LOCK_FILE" || usage_error "Cannot open scan lock: $SECURITY_LOCK_FILE"
if command -v flock >/dev/null 2>&1; then
    flock -n 8 || usage_error "Another security scan is already running"
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/security-check.XXXXXX")" \
    || usage_error "Cannot create temporary directory"
cleanup() {
    rm -r -- "$WORK_DIR" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$WORK_DIR/sites"

php_security() {
    php -d "memory_limit=${SECURITY_PHP_MEMORY_LIMIT}" "$SECURITY_HELPER" "$@"
}

log_line() {
    local message=$1
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$message" >> "$SECURITY_LOG_FILE"
}

file_age_hours() {
    local path=$1 modified now
    if modified=$(stat -c %Y "$path" 2>/dev/null); then
        :
    elif modified=$(stat -f %m "$path" 2>/dev/null); then
        :
    else
        printf '%s\n' "999999"
        return
    fi
    now=$(date +%s)
    printf '%s\n' $(( (now - modified) / 3600 ))
}

file_modified_epoch() {
    local path=$1
    if stat -c %Y "$path" 2>/dev/null; then
        return
    fi
    if stat -f %m "$path" 2>/dev/null; then
        return
    fi
    printf '%s\n' "0"
}

FEED_CACHE_VALID=false
if [ -f "$SECURITY_FEED_CACHE" ] \
    && php_security validate-feed "$SECURITY_FEED_CACHE" >/dev/null 2>&1; then
    FEED_CACHE_VALID=true
fi

fetch_feed() {
    local tmp auth_config age http_code
    tmp="${WORK_DIR}/wordfence.json"
    auth_config="${WORK_DIR}/curl-auth.conf"

    if [ -z "$WORDFENCE_API_TOKEN" ]; then
        log_line "Vulnerability update skipped: WORDFENCE_API_TOKEN is empty"
        return 1
    fi
    case "$WORDFENCE_API_TOKEN" in
        *[!A-Za-z0-9._-]*)
            log_line "Vulnerability update rejected: token contains unsupported characters"
            return 1
            ;;
    esac

    printf 'header = "Authorization: Bearer %s"\n' "$WORDFENCE_API_TOKEN" > "$auth_config"
    chmod 600 "$auth_config"
    http_code=$(curl -sS --compressed --connect-timeout 10 --max-time 180 \
        --config "$auth_config" --output "$tmp" --write-out '%{http_code}' \
        "$WORDFENCE_API_URL") || {
        log_line "Vulnerability update failed: Wordfence network request failed"
        return 1
    }
    if [ "$http_code" = "401" ] || [ "$http_code" = "403" ]; then
        log_line "Vulnerability update failed: API token rejected (use Account > Integrations token, not plugin license key)"
        return 1
    fi
    if [ "$http_code" = "429" ]; then
        log_line "Vulnerability update failed: Wordfence rate limit reached"
        return 1
    fi
    if [ "$http_code" != "200" ]; then
        log_line "Vulnerability update failed: Wordfence returned HTTP ${http_code}"
        return 1
    fi
    if ! php_security validate-feed "$tmp" >/dev/null 2>&1; then
        log_line "Vulnerability update failed: response did not match the expected contract"
        return 1
    fi
    mv -f "$tmp" "$SECURITY_FEED_CACHE"
    chmod 600 "$SECURITY_FEED_CACHE" 2>/dev/null || true
    FEED_CACHE_VALID=true
    age=$(file_age_hours "$SECURITY_FEED_CACHE")
    log_line "Vulnerability intelligence updated (age=${age}h)"
    return 0
}

FEED_STATUS="unavailable"
if [ "$OFFLINE" = true ]; then
    if [ "$FEED_CACHE_VALID" = true ]; then
        if [ "$(file_age_hours "$SECURITY_FEED_CACHE")" -le "$SECURITY_FEED_MAX_AGE_HOURS" ]; then
            FEED_STATUS="offline_fresh"
        else
            FEED_STATUS="offline_stale"
        fi
    fi
else
    feed_due=true
    if [ "$FEED_CACHE_VALID" = true ] \
        && [ "$(file_age_hours "$SECURITY_FEED_CACHE")" -lt "$SECURITY_FETCH_INTERVAL_HOURS" ]; then
        feed_due=false
        FEED_STATUS="cached"
    fi
    if [ "$feed_due" = true ]; then
        if fetch_feed; then
            FEED_STATUS="updated"
        elif [ "$FEED_CACHE_VALID" = true ]; then
            if [ "$(file_age_hours "$SECURITY_FEED_CACHE")" -le "$SECURITY_FEED_MAX_AGE_HOURS" ]; then
                FEED_STATUS="cached"
            else
                FEED_STATUS="stale"
            fi
        fi
    fi
fi

if [ "$UPDATE_ONLY" = true ]; then
    if [ "$FEED_STATUS" = "updated" ] || [ "$FEED_STATUS" = "cached" ]; then
        [ "$QUIET" = true ] || printf 'Vulnerability feed: %s\n' "$FEED_STATUS"
        exit 0
    fi
    printf 'Vulnerability feed update failed: %s\n' "$FEED_STATUS" >&2
    exit 2
fi

fetch_checksum() {
    local type=$1 cache_name=$2 url=$3 destination tmp http_code
    destination="${SECURITY_CHECKSUM_CACHE}/${cache_name}"
    tmp="${WORK_DIR}/${cache_name}.tmp"

    if [ -f "$destination" ] \
        && [ "$(file_age_hours "$destination")" -lt "$SECURITY_CHECKSUM_MAX_AGE_HOURS" ]; then
        return 0
    fi
    if [ -f "${destination}.unavailable" ] \
        && [ "$(file_age_hours "${destination}.unavailable")" -lt "$SECURITY_CHECKSUM_MAX_AGE_HOURS" ]; then
        return 0
    fi

    http_code=$(curl -sS --connect-timeout 10 --max-time 45 \
        --output "$tmp" --write-out '%{http_code}' "$url") || {
        rm -f "$tmp"
        return 1
    }
    if [ "$http_code" = "404" ]; then
        : > "${destination}.unavailable"
        rm -f "$tmp"
        return 0
    fi
    if [ "$http_code" != "200" ] \
        || ! php_security validate-checksum "$type" "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"
        return 1
    fi
    mv -f "$tmp" "$destination"
    rm -f "${destination}.unavailable"
    chmod 600 "$destination" 2>/dev/null || true
}

prepare_checksums() {
    local root=$1 type cache_name url
    while IFS=$'\t' read -r type cache_name url; do
        [ -n "$type" ] || continue
        fetch_checksum "$type" "$cache_name" "$url" \
            || log_line "Checksum fetch failed: ${type} ${url}"
    done < <(php_security checksum-requests "$root")
}

scan_one_site() {
    local domain=$1 root=$2 site_type=${3:-production} feed_path result_path
    result_path="${WORK_DIR}/sites/${domain}.json"
    if [ "$MODE" = "full" ] && [ "$OFFLINE" = false ] && [ -d "$root" ]; then
        prepare_checksums "$root"
    fi
    feed_path="$ACTIVE_FEED"
    if ! php_security scan-site \
        "$domain" "$root" "$feed_path" "$MODE" "$SECURITY_CHECKSUM_CACHE" "$site_type" > "$result_path"; then
        log_line "Site scan helper failed: ${domain}"
        rm -f "$result_path"
        return 1
    fi
    return 0
}

scan_failures=0
site_count=0
SITE_MANIFEST="${WORK_DIR}/sites.tsv"
if [ -n "$SELECTED_SITE" ]; then
    if ! registry_read "$SELECTED_SITE"; then
        usage_error "Site is not registered: $SELECTED_SITE"
    fi
    site_count=1
    printf '%s\t%s\t%s\n' "$SELECTED_SITE" "${REG_DOC_ROOT:-}" "${REG_TYPE:-production}" >> "$SITE_MANIFEST"
else
    while IFS= read -r domain; do
        [ -n "$domain" ] || continue
        if ! registry_read "$domain"; then
            log_line "Registry read failed: ${domain}"
            scan_failures=$((scan_failures + 1))
            continue
        fi
        site_count=$((site_count + 1))
        printf '%s\t%s\t%s\n' "$domain" "${REG_DOC_ROOT:-}" "${REG_TYPE:-production}" >> "$SITE_MANIFEST"
    done < <(registry_list)
fi

if [ "$site_count" -eq 0 ]; then
    usage_error "No registered sites found in $SITES_DIR"
fi

ACTIVE_FEED="-"
if [ "$FEED_CACHE_VALID" = true ]; then
    ACTIVE_FEED="${WORK_DIR}/relevant-feed.json"
    if ! php_security filter-feed "$SECURITY_FEED_CACHE" "$SITE_MANIFEST" > "$ACTIVE_FEED"; then
        ACTIVE_FEED="-"
        FEED_STATUS="filter_error"
        log_line "Vulnerability feed filtering failed"
    fi
fi

while IFS=$'\t' read -r domain root site_type; do
    [ -n "$domain" ] || continue
    scan_one_site "$domain" "$root" "$site_type" || scan_failures=$((scan_failures + 1))
done < "$SITE_MANIFEST"

if [ "$scan_failures" -gt 0 ]; then
    FEED_STATUS="scan_error"
fi

REPORT_TMP="${WORK_DIR}/report.json"
FEED_MODIFIED_EPOCH=0
if [ "$FEED_CACHE_VALID" = true ]; then
    FEED_MODIFIED_EPOCH=$(file_modified_epoch "$SECURITY_FEED_CACHE")
fi
php_security report \
    "$MODE" \
    "$FEED_STATUS" \
    "$WORK_DIR/sites" \
    "$FEED_MODIFIED_EPOCH" \
    "$SECURITY_FEED_MAX_AGE_HOURS" > "$REPORT_TMP" \
    || usage_error "Could not build security report"

report_stamp=$(date -u '+%Y%m%dT%H%M%SZ')
REPORT_PATH="${SECURITY_REPORT_DIR}/${report_stamp}.json"
cp "$REPORT_TMP" "$REPORT_PATH"
cp "$REPORT_TMP" "${SECURITY_REPORT_DIR}/latest.json"
chmod 600 "$REPORT_PATH" "${SECURITY_REPORT_DIR}/latest.json" 2>/dev/null || true

summary_line=$(php_security summary-line "$REPORT_TMP")
log_line "$summary_line"

send_webhook=false
if [ -n "$SECURITY_WEBHOOK_URL" ]; then
    fingerprint=$(php_security fingerprint "$REPORT_TMP")
    old_fingerprint=""
    old_time=0
    if [ -f "$SECURITY_STATE_FILE" ]; then
        IFS='|' read -r old_fingerprint old_time < "$SECURITY_STATE_FILE" || true
    fi
    now=$(date +%s)
    elapsed=$(( (now - ${old_time:-0}) / 3600 ))
    if [ "$FORCE" = true ] \
        || [ "$fingerprint" != "$old_fingerprint" ] \
        || [ "$elapsed" -ge "$SECURITY_WEBHOOK_THROTTLE_HOURS" ]; then
        send_webhook=true
    fi
    if [ "$send_webhook" = true ]; then
        if curl -fsS --connect-timeout 10 --max-time 30 \
            -H 'Content-Type: application/json' \
            --data-binary "@${REPORT_TMP}" "$SECURITY_WEBHOOK_URL" >/dev/null; then
            printf '%s|%s\n' "$fingerprint" "$now" > "$SECURITY_STATE_FILE"
            chmod 600 "$SECURITY_STATE_FILE" 2>/dev/null || true
            log_line "Security webhook sent"
        else
            log_line "Security webhook failed"
        fi
    fi
fi

if [ "$QUIET" = true ]; then
    printf '%s\n' "$summary_line"
    php_security immediate-actions "$REPORT_TMP"
else
    php_security summary "$REPORT_TMP"
    printf 'Report: %s\n' "$REPORT_PATH"
fi

php_security exit-code "$REPORT_TMP"
