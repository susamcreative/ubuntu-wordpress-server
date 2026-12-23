#!/usr/bin/env bash
#
# promote-site.sh — give a finished dev site its real domain
#
# A rename: the dev site becomes the production site, and the dev domain sends visitors on to
# the new one. The certificate comes first, so nothing changes while the new domain does not
# point here yet. The database is saved before the address changes. When a step fails, the
# dev site is put back as it was.
#
# USAGE:  ./apps/promote-site.sh [--keep-hidden] <dev domain> <new domain>
#
#   --keep-hidden   Do not open the site to search engines yet
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"

# The dev domain answers with a permanent redirect, over HTTPS too when it has a certificate.
redirect_config() {     # <dev domain> <new domain> <certificate folder or "">
    printf 'server {\n    listen 80;\n    listen [::]:80;\n'
    [ -z "$3" ] || printf '    listen 443 ssl;\n    listen [::]:443 ssl;\n    ssl_certificate %s/fullchain.pem;\n    ssl_certificate_key %s/privkey.pem;\n' "$3" "$3"
    printf '    server_name %s;\n    return 301 https://%s$request_uri;\n}\n' "$1" "$2"
}

promote_site() {    # <dev domain> <new domain> <keep hidden?>
    local dev=$1 new=$2 folder new_folder="${WEB_ROOT}/$2" db prefix user saved child inside
    registry_read "$dev" || { warning "not registered: $dev"; return 1; }
    [ "$REG_TYPE" = dev ] && [ "$REG_STATUS" = active ] || { warning "$dev is not an active dev site (TYPE $REG_TYPE, STATUS $REG_STATUS)"; return 1; }
    folder=$REG_DOC_ROOT db=$REG_DB_NAME prefix=$REG_TABLE_PREFIX user=$REG_SITE_USER
    ! as_root test -e "$new_folder" || { warning "the folder exists already: $new_folder"; return 1; }
    ! as_root test -e "${NGINX_AVAILABLE}/$new.conf" || { warning "nginx has a configuration for $new already"; return 1; }
    can_restore_into "$dev" || { warning "$GUARD_REASON"; return 1; }
    find_certificate "$new" >/dev/null || obtain_certificate "$new" || { warning "no certificate for $new. Does it point here?"; return 1; }
    saved="$(save_database "$db" "$dev" pre-promotion)" || return 1

    registry_set "$dev" STATUS promoting
    undo() {
        warning "stopped at: $1. Putting $dev back"
        registry_delete "$new"
        as_root test -e "$folder" || as_root mv "$new_folder" "$folder"
        import_database "$db" "$saved" || warning "import the database yourself: $saved"
        remove_site_config "$new"; reload_nginx
        registry_set "$dev" STATUS active; return 1
    }
    rebind_urls "$folder" "$dev" "$new" >/dev/null || { undo "changing the address"; return 1; }
    as_root mv "$folder" "$new_folder" || { undo "renaming the folder"; return 1; }
    set_wpconfig_value "$new_folder" "$user" WP_CACHE_KEY_SALT "$(random_text 16)" || { undo "changing wp-config.php"; return 1; }
    clear_generated_files "$new_folder" "$user"
    # First the record, then online: without a record the live site would get no backups.
    registry_read "$dev"
    REG_TYPE=production REG_PARENT='' REG_STATUS=active REG_DOC_ROOT=$new_folder REG_BACKUP_FREQ=daily REG_REDIRECT_FROM=$dev
    registry_save "$new" || { undo "writing the record"; return 1; }
    render_site_config "${NGINX_AVAILABLE}/template.conf" "$new" "$new_folder" "$user" "$(find_certificate "$new")" | install_site_config "$new" || { undo "nginx"; return 1; }

    # The site is live. What follows cannot take it down any more, so it only warns.
    registry_delete "$dev"
    # Staging copies inside the site moved along.
    while IFS= read -r child; do
        registry_set "$child" PARENT "$new"
        inside="$(registry_field "$child" DOC_ROOT)"; case "$inside" in "$folder"/*) ;; *) continue ;; esac
        registry_set "$child" DOC_ROOT "$new_folder${inside#"$folder"}"
        as_root sed "s#$folder/#$new_folder/#g" "${NGINX_AVAILABLE}/$child.conf" | install_site_config "$child" || warning "correct the nginx configuration of $child yourself"
    done < <(registry_list PARENT "$dev")

    setup_cache_purge "$new" "$user" && write_site_cron "$new_folder" "$user" || warning "set up cache clearing and scheduled tasks yourself (docs/Site Users.md)"
    as_root systemctl disable -q --now "wp-cache-purge@$dev.path" 2>/dev/null
    as_root rm -rf "${PURGE_ROOT:?}/${dev:?}" "${CACHE_ROOT:?}/${dev:?}"
    as_root rm -f "${LOGS_ROOT}/$dev.access.log" "${LOGS_ROOT}/$dev.error.log"
    redirect_config "$dev" "$new" "$(find_certificate "$dev")" | install_site_config "$dev" || warning "$dev does not redirect to $new"
    [ -n "$3" ] || set_indexing "$db" "$prefix" 1 || warning "open the site to search engines yourself: Settings > Reading"
    log_operation promote-site "$dev to $new"
}

main() {
    local hidden='' dev new
    case "${1:-}" in -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;; --keep-hidden) hidden=1; shift ;; esac
    [ $# -eq 2 ] || error_exit "Usage: $0 [--keep-hidden] <dev domain> <new domain>"
    dev=$1 new=$2
    refuse_root
    is_valid_domain "$new" || error_exit "not a valid domain: $new"
    ! registry_exists "$new" || error_exit "already registered: $new"
    acquire_lifecycle_lock
    require_mysql_root
    echo "Promoting $dev to $new"
    promote_site "$dev" "$new" "$hidden" || error_exit "$dev was not promoted"
    success "$new is live, and $dev sends visitors there"
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
