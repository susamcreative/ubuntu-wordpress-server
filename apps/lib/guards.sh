#!/usr/bin/env bash
#
# guards.sh — the only place where a site's database and files are destroyed
#
# The can_... functions only decide. When they refuse, GUARD_REASON says why. The safe_...
# functions ask them first, save what is there, and then act.
#

GUARD_REASON=''

# The real path of a folder, also when only the site's user may enter it.
real_dir() { as_root readlink -f -- "$1" 2>/dev/null || printf '%s\n' "$1"; }

# May the database of <domain> be dropped? Only when its record names exactly this
# database, the site is not protected, and no other record or wp-config.php uses it.
can_drop_database() {       # <db> <domain>
    local db=$1 domain=$2 other wpc own
    registry_read "$domain" || { GUARD_REASON="'$domain' is not registered"; return 1; }
    [ "$REG_DB_NAME" = "$db" ] || { GUARD_REASON="the record of '$domain' names the database '$REG_DB_NAME', not '$db'"; return 1; }
    [ "$REG_PROTECTED" != true ] || { GUARD_REASON="'$domain' is PROTECTED"; return 1; }
    is_site_name "$db" || { GUARD_REASON="'$db' is not a website's database"; return 1; }
    is_local_db || { GUARD_REASON="its database is on another server ($REG_DB_HOST)"; return 1; }
    other="$(registry_list DB_NAME "$db" | grep -vxF "$domain" | head -1)"
    [ -z "$other" ] || { GUARD_REASON="the database '$db' is also used by $other"; return 1; }
    own="$(real_dir "$REG_DOC_ROOT")"
    while IFS= read -r wpc; do
        [ "$(real_dir "$(dirname "$wpc")")" != "$own" ] || continue
        read_wpconfig "$wpc" && [ "$WPC_DB_NAME" = "$db" ] || continue
        GUARD_REASON="the database '$db' is also used by $(dirname "$wpc")"; return 1
    done < <(find_wpconfigs)
    return 0
}

# A database or user that a website can have, not one of the server's own.
is_site_name() { is_valid_dbname "$1" && case "$1" in mysql|sys|information_schema|performance_schema|root|mariadb) return 1 ;; esac; }

# These scripts manage local databases. Acting on a local one that happens to have the same
# name as a remote one would be wrong.
is_local_db() { case "$REG_DB_HOST" in ''|localhost|localhost:*|127.0.0.1|127.0.0.1:*) return 0 ;; *) return 1 ;; esac; }

# May a site's folder be removed? Not while another site uses it or is inside it, registered
# or not, such as a staging copy that a plugin made.
can_remove_docroot() {      # <folder> <domain>
    local path nested d; path="$(real_dir "$1")"
    while IFS= read -r d; do
        [ "$d" != "$2" ] || continue
        case "$(real_dir "$(registry_field "$d" DOC_ROOT)")/" in "$path"/*) GUARD_REASON="the site $d is in $path too"; return 1 ;; esac
    done < <(registry_list)
    nested="$(as_root find "$path" -mindepth 2 -name wp-config.php -type f 2>/dev/null | head -1)"
    [ -z "$nested" ] || { GUARD_REASON="another WordPress is inside it: $(dirname "$nested")"; return 1; }
}

# May a backup replace what <domain> has now? The database has to be this site's alone:
# after a promotion the live site uses the one of the old dev domain.
can_restore_into() {        # <domain>
    registry_read "$1" || { GUARD_REASON="'$1' is not registered"; return 1; }
    can_drop_database "$REG_DB_NAME" "$1" || return 1
    ! as_root test -f "$REG_DOC_ROOT/wp-config.php" || verify_binding "$1"
}

# May a copy that a plugin made be registered as staging? Not while it still uses the
# database of a registered site: removing the copy would then delete the live data. The copy
# also has to be able to log in, or its wp-config.php could name anybody's database.
can_adopt_staging() {       # <folder>
    local owner
    read_wpconfig "$1/wp-config.php" && is_site_name "$WPC_DB_NAME" && is_site_name "$WPC_DB_USER" || { GUARD_REASON="no usable wp-config.php in $1"; return 1; }
    owner="$(registry_list DB_NAME "$WPC_DB_NAME" | head -1)"
    [ -z "$owner" ] || { GUARD_REASON="the copy still uses the live database of $owner ($WPC_DB_NAME). Make a new copy"; return 1; }
    mysql_as "$WPC_DB_USER" "$WPC_DB_PASSWORD" --database="$WPC_DB_NAME" -e 'SELECT 1' >/dev/null 2>&1 || { GUARD_REASON="the copy cannot log in to its database $WPC_DB_NAME"; return 1; }
}

# Do the record and wp-config.php name the same database?
verify_binding() {          # <domain>
    registry_read "$1" || { GUARD_REASON="'$1' is not registered"; return 1; }
    read_wpconfig "$REG_DOC_ROOT/wp-config.php" || { GUARD_REASON="cannot read $REG_DOC_ROOT/wp-config.php"; return 1; }
    local k r w; : "${REG_DB_HOST:=localhost}"
    for k in DB_NAME DB_USER DB_HOST TABLE_PREFIX; do
        r="REG_$k"; w="WPC_$k"
        [ "${!r}" = "${!w}" ] || { GUARD_REASON="$k is '${!r}' in the record but '${!w}' in wp-config.php"; return 1; }
    done
}

# Where the records and the server disagree: one "severity|domain or folder|message" per line.
registry_problems() {
    local d wpc dir known='' since
    while IFS= read -r d; do
        registry_read "$d"; dir="$REG_DOC_ROOT"; known="$known$(real_dir "$dir")"$'\n'
        case "$REG_STATUS" in
            active)
                if ! as_root test -d "$dir"; then echo "warning|$d|its folder is gone: $dir"
                elif ! verify_binding "$d"; then echo "critical|$d|$GUARD_REASON"; fi ;;
            *)  since=${REG_STATUS_SINCE:-0}
                [ $(( $(date +%s) - since )) -lt 86400 ] || echo "warning|$d|has been '$REG_STATUS' for more than a day: a script stopped halfway" ;;
        esac
    done < <(registry_list)
    while IFS= read -r wpc; do
        dir="$(real_dir "$(dirname "$wpc")")"
        grep -qxF "$dir" <<<"$known" || echo "warning|$dir|WordPress without a record: no backups and no security scans"
    done < <(find_wpconfigs)
}

# --- destroying -------------------------------------------------------------------

# A folder under backups/<domain>/ that only the admin and root can open.
backup_folder() {   # <domain> <name>
    local dir="${BACKUP_ROOT}/$1"
    as_root mkdir -p "$dir/$2" && as_root chown "$(id -un)" "$dir" "$dir/$2" && as_root chmod 700 "$dir" "$dir/$2" \
        || { warning "cannot create $dir/$2" >&2; return 1; }
    printf '%s\n' "$dir/$2"
}

# Save a database before it is replaced or dropped. Prints the file. Never overwrites an
# earlier copy: after a failed restore, the first one is the good one.
save_database() {   # <db> <domain> <folder name>
    local dir file n=1; dir="$(backup_folder "$2" "$3")" || return 1
    file="$dir/$1_$(date '+%y.%m.%d_%H.%M.%S')"
    while [ -e "$file.sql.gz" ]; do n=$((n+1)); file="${file%.n*}.n$n"; done
    if mysqldump_root "$1" > "$file.sql" 2>/dev/null && gzip "$file.sql"; then printf '%s\n' "$file.sql.gz"; return 0; fi
    rm -f "$file.sql"; warning "cannot save the database $1" >&2; return 1
}

safe_drop_database() {      # <db> <domain>
    local saved
    can_drop_database "$1" "$2" || { warning "not dropped: $GUARD_REASON"; return 1; }
    database_exists "$1"; case $? in 1) return 0 ;; 2) warning "the database does not answer: nothing was dropped"; return 1 ;; esac
    saved="$(save_database "$1" "$2" pre-removal)" || return 1
    mysql_root -e "DROP DATABASE \`$1\`" || return 1
    info "Database saved: $saved"
    log_operation drop-database "$1 ($2)"
}

# Replace a site's database with the dump of a backup. When the import fails, the database
# is put back as it was.
safe_import_database() {    # <db> <domain> <dump.sql.gz>
    local saved=''
    can_restore_into "$2" || { warning "not restored: $GUARD_REASON"; return 1; }
    # The last line of a complete dump. Without this check, one that was cut off would
    # import without an error, and tables would be missing.
    gunzip -c "$3" 2>/dev/null | tail -n 3 | grep -q '^-- Dump completed' || { warning "the dump in this backup is incomplete: nothing was changed"; return 1; }
    database_exists "$1"; case $? in
        0) saved="$(save_database "$1" "$2" pre-restore)" || return 1; info "Current database saved: $saved" ;;
        2) warning "the database does not answer: nothing was changed"; return 1 ;;
    esac
    if import_database "$1" "$3"; then log_operation restore-database "$1 ($2)"; return 0; fi
    warning "the import failed"
    if [ -z "$saved" ]; then mysql_root -e "DROP DATABASE IF EXISTS \`$1\`"
    elif import_database "$1" "$saved"; then info "The database is as it was."
    else warning "the database could not be put back either. Import it yourself: $saved"; fi
    return 1
}
import_database() {     # <db> <dump.sql.gz> — replaces it without asking: only for a copy that was just saved
    mysql_root -e "DROP DATABASE IF EXISTS \`$1\`; CREATE DATABASE \`$1\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_520_ci" \
        && gunzip -c "$2" | mysql_root "$1"
}

safe_remove_docroot() {     # <folder> <domain>
    can_remove_docroot "$1" "$2" || { warning "not removed: $GUARD_REASON"; return 1; }
    case "$(real_dir "$1")" in "$(real_dir "$WEB_ROOT")"/?*) ;; *) warning "not removed: $1 is not inside $WEB_ROOT"; return 1 ;; esac
    as_root rm -rf "$1" && ! as_root test -e "$1" || { warning "could not remove all of $1"; return 1; }
    log_operation remove-files "$1 ($2)"
}

# Remove a site's certificate, unless it covers other names or another configuration uses it.
safe_remove_certificate() { # <domain>
    local live="${LETSENCRYPT_LIVE}/$1" others
    as_root test -d "$live" || return 0
    others="$({ as_root openssl x509 -in "$live/fullchain.pem" -noout -ext subjectAltName 2>/dev/null | grep -oE 'DNS:[^, ]+' | cut -d: -f2 | grep -vxF -e "$1" -e "www.$1"
                as_root grep -rlF "$live/" "$NGINX_AVAILABLE" 2>/dev/null | grep -vxF "${NGINX_AVAILABLE}/$1.conf"; } | tr '\n' ' ')"
    if [ -n "$others" ]; then info "Certificate kept, it is also used by: $others"; return 0; fi
    as_root certbot delete --cert-name "$1" --non-interactive >/dev/null 2>&1 || warning "the certificate was not removed"
}
