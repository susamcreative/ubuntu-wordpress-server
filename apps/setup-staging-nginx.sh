#!/usr/bin/env bash
#
# setup-staging-nginx.sh — put a staging copy that a plugin made online
#
# Cloning plugins (WP Staging, Duplicator and others) copy a site into a folder, but cannot
# set up the server. This gives the copy its nginx configuration and record: no page cache,
# hidden from search engines, and the same system user as the site it is a copy of. A copy
# that still uses the live database is refused, because removing it would delete that.
#
# USAGE:  ./apps/setup-staging-nginx.sh [--no-ssl] staging.<domain> [<folder>]
#
# Without a folder it looks in staging/ and wp-content/staging/ inside the site, and in
# www/staging.<domain>. Remove the copy with remove-site.sh.
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"

find_copy() {       # <staging domain>
    local f; for f in "${WEB_ROOT}/${1#staging.}/staging" "${WEB_ROOT}/${1#staging.}/wp-content/staging" "${WEB_ROOT}/$1"; do
        as_root test -f "$f/wp-config.php" && { printf '%s\n' "$f"; return 0; }
    done
    return 1
}

adopt_staging() {   # <staging domain> <folder> <template>
    local domain=$1 folder=$2 tpl=$3 parent=${1#staging.} user cert=''
    registry_exists "$parent" || { warning "not registered: $parent"; return 1; }
    as_root test -f "$folder/wp-load.php" || { warning "no complete WordPress in $folder"; return 1; }
    can_adopt_staging "$folder" || { warning "$GUARD_REASON"; return 1; }
    user="$(registry_field "$parent" SITE_USER)"
    if [ "$tpl" != template_no_ssl.conf ] && ! { find_certificate "$domain" >/dev/null || obtain_certificate "$domain"; }; then
        warning "no certificate for $domain. Does it point here? HTTP only for now"; tpl=template_no_ssl.conf
    fi
    [ "$tpl" = template_no_ssl.conf ] || cert="$(find_certificate "$domain")"
    set_site_permissions "$folder" "$user" || return 1
    render_site_config "${NGINX_AVAILABLE}/$tpl" "$domain" "$folder" "$user" "$cert" \
        | sed "s/^\([[:space:]]*\)server_name $domain;/&\n\1add_header X-Robots-Tag \"noindex, nofollow\" always;/" | install_site_config "$domain" || return 1
    read_wpconfig "$folder/wp-config.php"; registry_clear
    REG_TYPE=staging REG_PARENT=$parent REG_STATUS=active REG_CREATED="$(date +%F)" REG_PROTECTED=false REG_BACKUP_FREQ=none
    REG_DB_NAME=$WPC_DB_NAME REG_DB_USER=$WPC_DB_USER REG_DB_HOST=$WPC_DB_HOST REG_TABLE_PREFIX=$WPC_TABLE_PREFIX REG_DOC_ROOT=$folder REG_SITE_USER=$user
    registry_save "$domain" && log_operation adopt-staging "$domain"
}

main() {
    local tpl=template_no_caching.conf domain folder
    case "${1:-}" in -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;; --no-ssl) tpl=template_no_ssl.conf; shift ;; esac
    domain=${1:-} folder=${2:-}
    case "$domain" in staging.?*) ;; *) error_exit "Usage: $0 [--no-ssl] staging.<domain> [<folder>]" ;; esac
    refuse_root
    is_valid_domain "$domain" || error_exit "not a valid domain: $domain"
    ! registry_exists "$domain" || error_exit "already registered: $domain"
    [ -n "$folder" ] || folder="$(find_copy "$domain")" || error_exit "no copy found. Name its folder: $0 $domain <folder>"
    acquire_lifecycle_lock
    adopt_staging "$domain" "${folder%/}" "$tpl" || error_exit "$domain is not online"
    success "$domain is online"
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
