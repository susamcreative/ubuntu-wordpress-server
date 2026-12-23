#!/usr/bin/env bash
#
# remove-site.sh — remove a site of any kind, staging copies included
#
# Shows what belongs to the site, then asks separately about the database, the files and the
# backups. Everything that can refuse is checked first, so a refusal means that nothing was
# removed. The database is saved to backups/<domain>/pre-removal/ before it goes. A
# certificate, database user or system user that another site needs is kept.
#
# USAGE:
#   ./apps/remove-site.sh [options] [<domain>]
#
# OPTIONS:
#   --dry-run            Only show what would be removed
#   --force              Do not ask. On its own this keeps the database, files and backups;
#                        name what may go: --database --files --backups
#   --ignore-mismatch    Go on although wp-config.php and the record disagree
#   -h, --help           Show this help
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"

# REMOVE_KEEP_DATABASE=1 and REMOVE_KEEP_FILES=1 keep them; REMOVE_BACKUPS=1 deletes the
# archives; REMOVE_FORCE=1 ignores a mismatch. Returns 1 when anything is left: the record
# then stays, and the command can be repeated.
do_remove_site() {      # <domain>
    local domain=$1 kids db folder user dbuser redirect
    registry_read "$domain" || { warning "not registered: $domain"; return 1; }
    db=$REG_DB_NAME folder=$REG_DOC_ROOT user=$REG_SITE_USER dbuser=$REG_DB_USER redirect=$REG_REDIRECT_FROM

    # Everything that can refuse
    [ "$REG_PROTECTED" != true ] || { warning "$domain is PROTECTED. Change that in its record first"; return 1; }
    kids="$(registry_list PARENT "$domain" | tr '\n' ' ')"
    [ -z "$kids" ] || { warning "remove these first, they belong to $domain: $kids"; return 1; }
    if as_root test -f "$folder/wp-config.php" && ! verify_binding "$domain"; then
        warning "$GUARD_REASON"
        [ "${REMOVE_FORCE:-}" = 1 ] || { warning "nothing was removed. Correct the record, or use --ignore-mismatch"; return 1; }
    fi
    [ "${REMOVE_KEEP_FILES:-}" = 1 ] || can_remove_docroot "$folder" "$domain" || { warning "nothing was removed: $GUARD_REASON"; return 1; }
    if [ "${REMOVE_KEEP_DATABASE:-}" != 1 ]; then
        can_drop_database "$db" "$domain" || { warning "nothing was removed: $GUARD_REASON"; return 1; }
        database_exists "$db"; [ $? != 2 ] || { warning "nothing was removed: the database does not answer"; return 1; }
    fi

    registry_set "$domain" STATUS removing || return 1
    if [ "${REMOVE_KEEP_DATABASE:-}" != 1 ]; then
        safe_drop_database "$db" "$domain" || { registry_set "$domain" STATUS active; return 1; }
        remove_database_user "$dbuser" "$domain"
    fi
    if [ "${REMOVE_KEEP_FILES:-}" != 1 ]; then
        ! as_root test -e "$folder" || safe_remove_docroot "$folder" "$domain" || return 1
        remove_site_user "$domain" "$user"
    elif [ -z "$(registry_list SITE_USER "$user" | grep -vxF "$domain")" ]; then
        as_root rm -f "${CRON_DIR}/$user"       # the files stay, but its tasks stop
    fi
    remove_site_config "$domain"
    [ -z "$redirect" ] || remove_site_config "$redirect"
    reload_nginx || { warning "nginx did not reload: run sudo nginx -t, then this again"; return 1; }
    safe_remove_certificate "$domain"
    [ -z "$redirect" ] || safe_remove_certificate "$redirect"
    as_root rm -rf "${CACHE_ROOT:?}/${domain:?}"
    as_root rm -f "${LOGS_ROOT}/$domain.access.log" "${LOGS_ROOT}/$domain.error.log"
    [ "${REMOVE_BACKUPS:-}" != 1 ] || as_root find "${BACKUP_ROOT}/$domain" -maxdepth 1 -type f -name "${domain}_*.tar.gz" -delete 2>/dev/null
    registry_delete "$domain"
    log_operation remove-site "$domain"
}

remove_database_user() {    # <user> <domain>
    local other wpc
    is_site_name "$1" || return 0
    other="$(registry_list DB_USER "$1" | grep -vxF "$2" | head -1)"
    [ -n "$other" ] || while IFS= read -r wpc; do
        read_wpconfig "$wpc" && [ "$WPC_DB_USER" = "$1" ] && [ "$(dirname "$wpc")" != "$(registry_field "$2" DOC_ROOT)" ] && { other="$(dirname "$wpc")"; break; }
    done < <(find_wpconfigs)
    if [ -n "$other" ]; then info "Database user $1 kept: $other uses it too"; return 0; fi
    mysql_root -e "DROP USER IF EXISTS '$1'@'localhost'" || warning "database user $1 not removed"
}

show_site() {       # <domain>
    registry_read "$1"
    echo "$1 ($REG_TYPE):"
    echo "  database     $REG_DB_NAME, user $REG_DB_USER"
    echo "  files        $REG_DOC_ROOT ($(as_root du -sh "$REG_DOC_ROOT" 2>/dev/null | cut -f1))"
    echo "  system user  $REG_SITE_USER"
    echo "  certificate  $(find_certificate "$1" || echo none)"
    echo "  backups      $(as_root find "${BACKUP_ROOT}/$1" -maxdepth 1 -name '*.tar.gz' 2>/dev/null | wc -l | tr -d ' ') archives"
    [ -z "$REG_REDIRECT_FROM" ] || echo "  redirect     from $REG_REDIRECT_FROM"
}

ask() { local a; read -rp "  $1 [y/N]: " a; [ "$a" = y ]; }

main() {
    local dry='' force='' database='' files='' domain='' typed
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;;
            --dry-run) dry=1 ;;
            --force) force=1 ;;
            --database) database=1 ;;
            --files) files=1 ;;
            --backups) REMOVE_BACKUPS=1 ;;
            --ignore-mismatch) REMOVE_FORCE=1 ;;
            -*) error_exit "unknown option: $1 (see --help)" ;;
            *) [ -z "$domain" ] || error_exit "more than one domain given"; domain=$1 ;;
        esac
        shift
    done
    refuse_root
    if [ -z "$domain" ]; then registry_list | sed 's/^/  /'; read -rp "Site to remove: " domain; fi
    is_valid_domain "$domain" && registry_exists "$domain" || error_exit "not registered: $domain"
    show_site "$domain"
    [ -z "$dry" ] || exit 0

    acquire_lifecycle_lock
    if [ -z "$force" ]; then
        read -rp "Type the domain to confirm: " typed
        [ "$typed" = "$domain" ] || error_exit "nothing was removed"
        ask "Delete the database?" && database=1
        ask "Delete the files?" && files=1
        ask "Delete the backups?" && REMOVE_BACKUPS=1
    fi
    [ -n "$database" ] || REMOVE_KEEP_DATABASE=1
    [ -n "$files" ] || REMOVE_KEEP_FILES=1
    do_remove_site "$domain" || error_exit "$domain was not removed completely"
    success "Removed $domain"
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
