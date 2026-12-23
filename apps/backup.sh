#!/usr/bin/env bash
#
# backup.sh — back up the sites, from root's crontab
#
# USAGE:  sudo ./apps/backup.sh daily | weekly | monthly
#
# Which sites are part of a run follows from BACKUP_FREQ in their records: a daily run takes
# the daily sites, a weekly run the daily and weekly ones, a monthly run all but "none".
#
# Each archive in backups/<domain>/ is complete: the files, the database and the record, so
# restore-backup.sh can bring back a site that is gone. Old archives are deleted after
# BACKUP_RETENTION_..., but never a site's newest one. The list of sites and server.conf are
# saved in backups/registry/. The run fails when one site fails, so the health check notices.
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"
umask 077       # archives hold passwords and personal data

: "${BACKUP_RETENTION_DAILY:=31}"
: "${BACKUP_RETENTION_WEEKLY:=91}"
: "${BACKUP_RETENTION_MONTHLY:=366}"
: "${BACKUP_RETENTION_REMOVED:=30}"

is_due() {      # <run> <BACKUP_FREQ of the site>
    case "$1:$2" in daily:daily|weekly:daily|weekly:weekly|monthly:daily|monthly:weekly|monthly:monthly) return 0 ;; *) return 1 ;; esac
}

backup_site() {     # <domain> <run> <date>
    local domain=$1 dir="${BACKUP_ROOT}/$1" archive="${BACKUP_ROOT}/$1/$1_$2_$3.tar.gz" work folder dump rc=1
    verify_binding "$domain" || { warning "$domain: not backed up, $GUARD_REASON"; return 1; }
    is_local_db || { warning "$domain: not backed up, its database is on $REG_DB_HOST"; return 1; }
    folder=$REG_DOC_ROOT dump="${REG_DB_NAME}_$3.sql"
    mkdir -p "$dir"; work="$(mktemp -d "$dir/.tmp.XXXXXX")" || return 1
    # The archive gets its name when it is complete, so half a backup never looks like one.
    if ! mysqldump_as "$WPC_DB_USER" "$WPC_DB_PASSWORD" --single-transaction "$REG_DB_NAME" > "$work/$dump"; then warning "$domain: saving the database failed"
    elif ! gzip "$work/$dump"; then warning "$domain: compressing the database failed"
    elif ! as_root tar -czf "$work/archive" --exclude='*/wp-content/cache' --exclude='*/wp-content/litespeed' \
            -C "$(dirname "$folder")" "$(basename "$folder")" -C "$work" "$dump.gz" -C "$SITES_DIR" "$domain.conf"; then warning "$domain: writing the archive failed"
    else as_root mv "$work/archive" "$archive"; rc=$?; fi
    rm -rf "$work"
    [ "$rc" != 0 ] || success "$domain ($(du -h "$archive" | cut -f1))"
    return $rc
}

delete_old_backups() {      # <run>
    local days dir newest
    case "$1" in daily) days=$BACKUP_RETENTION_DAILY ;; weekly) days=$BACKUP_RETENTION_WEEKLY ;; monthly) days=$BACKUP_RETENTION_MONTHLY ;; esac
    for dir in "$BACKUP_ROOT"/*/; do
        newest="$(ls -1t "$dir"*.tar.gz 2>/dev/null | head -1)"
        find "$dir" -maxdepth 1 -name "*_$1_*.tar.gz" ! -path "$newest" -mtime "+$days" -delete
        newest="$(ls -1t "$dir"pre-removal/*.sql.gz 2>/dev/null | head -1)"
        [ -z "$newest" ] || find "${dir}pre-removal" -name '*.sql.gz' ! -path "$newest" -mtime "+$BACKUP_RETENTION_REMOVED" -delete
    done
}

save_registry() {   # <date>
    local what=(sites.d); [ ! -f "$SERVER_CONF" ] || what+=(server.conf)
    mkdir -p "${BACKUP_ROOT}/registry" && tar -czf "${BACKUP_ROOT}/registry/registry_$1.tar.gz" -C "$APP_DIR" "${what[@]}" || return 1
    find "${BACKUP_ROOT}/registry" -name '*.tar.gz' -mtime "+$BACKUP_RETENTION_DAILY" -delete
}

main() {
    local run=${1:-} date domain failed=0
    case "$run" in daily|weekly|monthly) ;; -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;; *) error_exit "Usage: $0 daily | weekly | monthly" ;; esac
    date="$(date +%y.%m.%d_%H.%M)"
    echo "$date: $run backup"
    # No records although there are sites means that something is wrong, not that there is nothing to do.
    [ -n "$(registry_list)" ] || [ -z "$(find_wpconfigs)" ] || error_exit "there are sites in $WEB_ROOT but no records in $SITES_DIR: nothing is backed up"
    while IFS= read -r domain; do
        is_due "$run" "$(registry_field "$domain" BACKUP_FREQ)" || continue
        backup_site "$domain" "$run" "$date" || failed=1
    done < <(registry_list)
    save_registry "$date" || failed=1
    delete_old_backups "$run"
    return $failed
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
