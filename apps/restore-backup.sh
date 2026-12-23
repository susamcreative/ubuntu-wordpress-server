#!/usr/bin/env bash
#
# restore-backup.sh — bring a site back from a backup
#
# What is there now is saved first, in backups/<domain>/pre-restore/. When a step fails, the
# site is put back as it was. A site that was removed is built again completely: record,
# database, files, system user, certificate and nginx configuration.
#
# USAGE:
#   ./apps/restore-backup.sh [options] [<domain> [<archive>]]     # asks for what is missing
#
# OPTIONS:
#   --database-only   Leave the files as they are
#   --files-only      Leave the database as it is
#   --yes             Do not ask
#   -h, --help        Show this help
#
set -uo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/lib/common.sh"

# An archive holds the site's folder, a dump of its database and its record (backup.sh).
archive_member() { tar -tzf "$1" 2>/dev/null | grep -E "$2" | head -1; }     # <archive> <pattern>
archive_domain() { local r; r="$(archive_member "$1" '^[^/]+\.conf$')"; [ -n "$r" ] && printf '%s\n' "${r%.conf}"; }

# Swap the files. FILES_BEFORE is where the current ones went, and FILES_PLACED says that the
# new ones are in place. Both are set only after the move worked: undo_restore relies on it.
restore_files() {       # <domain> <archive>
    local domain=$1 folder tmp leaf before n
    registry_read "$domain"; folder=$REG_DOC_ROOT
    can_remove_docroot "$folder" "$domain" || { warning "$GUARD_REASON"; return 1; }
    leaf="$(archive_member "$2" '/wp-config\.php$' | cut -d/ -f1)"          # the site's name when the backup was made
    [ -n "$leaf" ] && tmp="$(as_root mktemp -d "$(dirname "$folder")/.restore.XXXXXX")" && as_root chown "$(id -un)" "$tmp" || { warning "no site files in this backup"; return 1; }
    tar -xzf "$2" -C "$tmp" "$leaf" 2>/dev/null || { as_root rm -rf "$tmp"; warning "cannot unpack the files"; return 1; }
    # The current wp-config.php stays: it holds the logins that work today.
    if as_root test -f "$folder/wp-config.php"; then
        rm -f "$tmp/$leaf/wp-config.php" && as_root cp -pP "$folder/wp-config.php" "$tmp/$leaf/" || { as_root rm -rf "$tmp"; warning "cannot keep the current wp-config.php"; return 1; }
    fi
    if as_root test -e "$folder"; then
        before="$(backup_folder "$domain" pre-restore)" && before="$before/files_$(date '+%y.%m.%d_%H.%M.%S')" \
            && as_root mv "$folder" "$before" && FILES_BEFORE=$before || { as_root rm -rf "$tmp"; warning "cannot move the current files aside"; return 1; }
    fi
    as_root mv "$tmp/$leaf" "$folder" && FILES_PLACED=1; n=$?
    as_root rm -rf "$tmp"; return $n
}

# A step failed: take away what this run put there, and bring back what was there before.
undo_restore() {        # <domain> <record restored too?>
    registry_read "$1"; local folder=$REG_DOC_ROOT
    [ -z "$FILES_PLACED" ] || safe_remove_docroot "$folder" "$1"
    [ -z "$FILES_BEFORE" ] || as_root mv "$FILES_BEFORE" "$folder"
    [ -z "$2" ] || registry_delete "$1"
    error_exit "nothing was restored: $1 is as it was"
}

restore_database() {    # <domain> <archive>
    local tmp member rc; tmp="$(mktemp -d)"; registry_read "$1"
    member="$(archive_member "$2" '^[^/]+\.sql\.gz$')"
    [ -n "$member" ] && tar -xzf "$2" -C "$tmp" "$member" && safe_import_database "$REG_DB_NAME" "$1" "$tmp/$member"; rc=$?
    rm -rf "$tmp"; return $rc
}

# After a removal the database user is gone too: make it again from wp-config.php. When the
# name exists with another password, another site may use it, so leave it alone.
ensure_database_user() {    # <domain>
    registry_read "$1"; read_wpconfig "$REG_DOC_ROOT/wp-config.php" || return 1
    mysql_as "$WPC_DB_USER" "$WPC_DB_PASSWORD" "$WPC_DB_NAME" -e 'SELECT 1' >/dev/null 2>&1 && return 0
    is_valid_dbuser "$WPC_DB_USER" && is_valid_dbname "$WPC_DB_NAME" || { warning "unusual database names in wp-config.php: create the user yourself"; return 1; }
    local p=${WPC_DB_PASSWORD//\\/\\\\}; p=${p//\'/\\\'}
    mysql_root 2>/dev/null <<SQL || { warning "the database user $WPC_DB_USER exists with another password, so another site may use it. Set a user of its own in wp-config.php"; return 1; }
CREATE USER '$WPC_DB_USER'@'localhost' IDENTIFIED BY '$p';
GRANT ALL PRIVILEGES ON \`$WPC_DB_NAME\`.* TO '$WPC_DB_USER'@'localhost';
SQL
}

# What a removed site needs besides its data.
rebuild_site() {        # <domain>
    registry_read "$1"; local folder=$REG_DOC_ROOT user=$REG_SITE_USER tpl=template.conf cert
    as_root test -f "${NGINX_AVAILABLE}/$1.conf" && { set_site_permissions "$folder" "$user"; return; }
    # Another site may have got the user name in the meantime.
    [ -z "$(registry_list SITE_USER "$user" | grep -vxF -e "$1" -e "$REG_PARENT")" ] || { user="$(new_site_user "$1")"; registry_set "$1" SITE_USER "$user"; }
    provision_site_user "$1" "$folder" "$user" || return 1
    connect_object_cache "$folder" "$user" || warning "the object cache has no login for this site"
    [ "$REG_TYPE" = production ] || tpl=template_no_caching.conf
    find_certificate "$1" >/dev/null || obtain_certificate "$1" || { warning "no certificate, so HTTP only for now"; tpl=template_no_ssl.conf; }
    cert="$(find_certificate "$1")"
    render_site_config "${NGINX_AVAILABLE}/$tpl" "$1" "$folder" "$user" "$cert" | install_site_config "$1"
}

# After a restore, cached objects would still show what came after the backup.
flush_object_cache() {  # <domain>
    registry_read "$1"
    as_user "$REG_SITE_USER" php -r 'require $argv[1]."/wp-load.php"; wp_cache_flush();' "$REG_DOC_ROOT" >/dev/null 2>&1
}

list_archives() { as_root find "${BACKUP_ROOT}/$1" -maxdepth 1 -name "$1_*.tar.gz" -type f 2>/dev/null | sort -r; }     # <domain>

main() {
    local domain='' archive='' what=both yes='' new_record='' of made n
    FILES_BEFORE='' FILES_PLACED='' COPY=''
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;;
            --database-only) what=database ;;
            --files-only) what=files ;;
            --yes) yes=1 ;;
            -*) error_exit "unknown option: $1 (see --help)" ;;
            *) if [ -z "$domain" ]; then domain=$1; elif [ -z "$archive" ]; then archive=$1; else error_exit "too many arguments"; fi ;;
        esac
        shift
    done
    refuse_root
    if [ -z "$domain" ]; then registry_list | sed 's/^/  /'; read -rp "Site to restore: " domain; fi
    is_valid_domain "$domain" || error_exit "not a valid domain: $domain"
    if [ -z "$archive" ]; then
        [ -n "$(list_archives "$domain")" ] || error_exit "no backups of $domain in ${BACKUP_ROOT}/$domain"
        list_archives "$domain" | xargs -n1 basename | cat -n
        read -rp "Number to restore: " n; [[ "$n" =~ ^[1-9][0-9]*$ ]] || exit 0
        archive="$(list_archives "$domain" | sed -n "${n}p")"
    fi

    # Only root can read the archives, so work on a copy.
    as_root test -f "$archive" || error_exit "no such file: $archive"
    COPY="$(mktemp -d)" || error_exit "cannot make a temporary folder"
    trap 'rm -rf "$COPY"' EXIT
    as_root cat "$archive" > "$COPY/a.tar.gz" && tar -tzf "$COPY/a.tar.gz" >/dev/null 2>&1 || error_exit "the archive is damaged, or the disk is full: $archive"

    # The domain, the archive and the record have to mean the same site.
    of="$(archive_domain "$COPY/a.tar.gz")" || error_exit "this is not a backup made by backup.sh"
    [ "$of" = "$domain" ] || error_exit "this is a backup of $of, not of $domain"
    acquire_lifecycle_lock
    require_mysql_root
    tar -xzf "$COPY/a.tar.gz" -C "$COPY" "$domain.conf" || error_exit "cannot unpack the record"
    if ! registry_exists "$domain"; then
        cp "$COPY/$domain.conf" "$SITES_DIR/" || error_exit "cannot restore the record"
        new_record=1 what=both
    elif [ "$what" != files ] && [ "$(SITES_DIR=$COPY registry_field "$domain" TABLE_PREFIX)" != "$(registry_field "$domain" TABLE_PREFIX)" ]; then
        error_exit "this backup is from an earlier installation of $domain. Remove the present one first (remove-site.sh), then restore it"
    fi
    if ! can_restore_into "$domain"; then
        n=$GUARD_REASON; [ -z "$new_record" ] || registry_delete "$domain"
        error_exit "not restored: $n"
    fi

    made="$(basename "$archive" .tar.gz)"; made="${made#"${domain}"_}"
    echo "Restore $domain from its backup $made: $([ "$what" = both ] && echo "database and files" || echo "$what only")."
    if [ -z "$yes" ]; then
        read -rp "Type 'yes' to go on: " n
        [ "$n" = yes ] || { [ -z "$new_record" ] || registry_delete "$domain"; error_exit "nothing was changed"; }
    fi

    if [ "$what" != database ]; then
        restore_files "$domain" "$COPY/a.tar.gz" || undo_restore "$domain" "$new_record"
    fi
    if [ "$what" != files ]; then
        restore_database "$domain" "$COPY/a.tar.gz" || undo_restore "$domain" "$new_record"
        ensure_database_user "$domain" || error_exit "the data is back, but the site cannot log in to its database"
    fi
    rebuild_site "$domain" || error_exit "the data is back, but a later step failed: see above"
    as_root find "${CACHE_ROOT}/$domain" -mindepth 1 -delete 2>/dev/null
    flush_object_cache "$domain"
    [ -z "$FILES_BEFORE" ] || info "The files from before: $FILES_BEFORE"
    log_operation restore "$domain from $made ($what)"
    success "Restored $domain. Check the site, the dashboard and a few uploads"
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
