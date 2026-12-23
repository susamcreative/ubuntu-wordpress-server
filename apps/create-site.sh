#!/usr/bin/env bash
#
# create-site.sh — create a WordPress site
#
# A new, empty WordPress, or a copy of a "blueprint" site that you keep as a template. Either
# way the site gets its own system user, PHP pool, database, certificate, nginx
# configuration, scheduled tasks and record.
#
# USAGE:
#   ./apps/create-site.sh <domain>              # empty WordPress
#   ./apps/create-site.sh <name or domain>      # copy of the blueprint, if there is one
#
# OPTIONS:
#   --vanilla            Empty WordPress, even when a blueprint exists
#   --from DOMAIN        Copy this blueprint (needed when there are several)
#   --no-cache           No page cache (easier while you develop)
#   --no-ssl             HTTP only, for a domain that does not point here yet
#   --admin-email EMAIL  WordPress admin email (default: ADMIN_EMAIL from server.conf)
#   --backup FREQ        daily | weekly | monthly | none (default: daily, copies weekly)
#   --yes                Do not ask anything
#   -h, --help           Show this help
#
# Everything is checked before anything is created. When a step fails, run the script again:
# it removes the half-made site and starts over.
#
set -uo pipefail
_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "${_DIR}/lib/common.sh"
source "${_DIR}/remove-site.sh"     # removes a half-made site

# --- which site, and from what --------------------------------------------------

# The full domain for what was typed. A short name needs a blueprint with a NAMESPACE.
resolve_site_domain() {     # <typed> <namespace>
    if is_bare_label "$1" && [ -n "$2" ]; then printf '%s.%s\n' "$1" "$2"; return 0; fi
    is_valid_domain "$1" && printf '%s\n' "$1"
}

# The blueprint to copy, or nothing for an empty WordPress.
select_blueprint() {        # <--from value>
    if [ -n "$1" ]; then printf '%s\n' "$1"; return 0; fi
    local all; all="$(registry_list TYPE blueprint)"
    [ "$(grep -c . <<<"$all")" -le 1 ] && printf '%s\n' "$all"
}

# --- checks -----------------------------------------------------------------------

check_requirements() {  # <domain> <folder> <template> <blueprint folder or "">
    local bad=0 c need=300 free
    for c in nginx php openssl mariadb certbot; do command -v "$c" >/dev/null 2>&1 || { warning "$c is not installed"; bad=1; }; done
    [ -d "$PHP_ETC/$PHP_VERSION/fpm" ] || { warning "PHP $PHP_VERSION is not installed"; bad=1; }
    systemctl cat wp-cache-purge@.path >/dev/null 2>&1 || { warning "cache clearing is not set up: docs/Install LEMP.md, Prepare Cache Clearing"; bad=1; }
    [ -f "${NGINX_AVAILABLE}/$3" ] || { warning "the nginx templates are missing: upload nginx/ to /etc/nginx/"; bad=1; }
    ! as_root test -e "$2" || { warning "the folder exists already: $2"; bad=1; }
    ! as_root test -e "${NGINX_AVAILABLE}/$1.conf" || { warning "nginx has a configuration for $1 already"; bad=1; }
    [ -z "$4" ] || need=$(( $(as_root du -sm "$4" | cut -f1) * 2 + 300 ))
    free="$(df -Pm "$WEB_ROOT" | awk 'NR==2 {print $4}')"
    [ "$free" -ge "$need" ] || { warning "not enough disk space: $free MB free, $need MB needed"; bad=1; }
    return $bad
}

# A certificate needs a domain that points here. Returns 1 to stop, 2 to go on with HTTP.
wait_for_dns() {    # <domain> <yes?>
    local a
    until domain_resolves "$1"; do
        warning "$1 does not point to a server yet"
        [ -z "$2" ] || return 1
        read -rp "  1) Check again  2) Go on with HTTP only  3) Stop: " a
        case "$a" in 2) return 2 ;; 3) return 1 ;; esac
    done
}

# --- steps ------------------------------------------------------------------------

step_failed() { warning "stopped at: $1"; return 1; }

# The record comes first, so an interrupted run leaves a trace that can be cleaned up.
register_new_site() {   # <domain> <type> <parent> <backup> <table prefix>
    registry_clear
    REG_TYPE=$2 REG_PARENT=$3 REG_STATUS=creating REG_STATUS_SINCE="$(date +%s)" REG_CREATED="$(date +%F)" REG_PROTECTED=false
    REG_DB_NAME="site_$(random_text 8)" REG_DB_USER="u_$(random_text 8)" REG_DB_HOST=localhost
    REG_TABLE_PREFIX=$5 REG_DOC_ROOT="${WEB_ROOT}/$1" REG_SITE_USER="$(new_site_user "$1")" REG_BACKUP_FREQ=$4
    registry_save "$1" || return 1
    DB_PASS="$(random_text 24)" WP_USER="$(random_text 10)" WP_PASS="$(random_text 20)"
}

create_database() {     # needs the record in REG_*. The password goes in on standard input
    mysql_root <<SQL
CREATE DATABASE IF NOT EXISTS \`$REG_DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_520_ci;
CREATE USER '$REG_DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';
GRANT ALL PRIVILEGES ON \`$REG_DB_NAME\`.* TO '$REG_DB_USER'@'localhost';
SQL
}

download_wordpress() {  # <folder>
    local tmp i ok=1; tmp="$(mktemp -d)"
    for i in 1 2 3; do curl -fsSL --max-time 300 -o "$tmp/wp.tgz" https://wordpress.org/latest.tar.gz && ok=0 && break; sleep 2; done
    [ "$ok" = 0 ] && [ "$(curl -fsSL --max-time 30 https://wordpress.org/latest.tar.gz.sha1)" = "$(openssl sha1 -r "$tmp/wp.tgz" | cut -d' ' -f1)" ] \
        && tar -xzf "$tmp/wp.tgz" -C "$1" --strip-components=1 && mkdir -p "$1/wp-content/uploads" "$1/wp-content/upgrade"; ok=$?
    rm -rf "$tmp"; return $ok
}

# WordPress's own installer, before the site is online: nobody else can open it first.
install_wordpress() {   # <folder> <user> <address> <email>
    printf '%s' "$WP_PASS" | as_user "$2" env WP_DIR="$1" WP_URL="$3" WP_ADMIN="$WP_USER" WP_MAIL="$4" "php$PHP_VERSION" -r '
        define("WP_INSTALLING", true); define("WP_SITEURL", getenv("WP_URL")); define("WP_HOME", getenv("WP_URL"));
        $_SERVER["HTTP_HOST"] = parse_url(getenv("WP_URL"), PHP_URL_HOST); $_SERVER["REQUEST_URI"] = "/";
        function wp_mail() { return true; }
        require getenv("WP_DIR")."/wp-load.php"; require ABSPATH."wp-admin/includes/upgrade.php";
        $r = wp_install($_SERVER["HTTP_HOST"], getenv("WP_ADMIN"), getenv("WP_MAIL"), true, "", stream_get_contents(STDIN));
        // WordPress tests readable addresses by opening the site, which is not online yet.
        update_option("permalink_structure", "/%postname%/"); delete_option("rewrite_rules");
        exit(empty($r["user_id"]) ? 1 : 0);' >/dev/null 2>&1
}

# A blueprint copy keeps the blueprint's own nginx rules. An empty site starts from the template.
site_config() {         # <template> <domain> <folder> <user> <certificate folder or ""> <blueprint or "">
    local src="${NGINX_AVAILABLE}/${6:-none}.conf"
    [ "$1" != template_no_ssl.conf ] && as_root test -f "$src" || { render_site_config "${NGINX_AVAILABLE}/$1" "$2" "$3" "$4" "$5"; return; }
    as_root sed -E "s/${6//./\\.}/$2/g; s#/run/php/[^;]*\.sock#/run/php/$4.sock#; \
        s#^([[:space:]]*ssl_certificate +)[^;]*;#\\1$5/fullchain.pem;#; s#^([[:space:]]*ssl_certificate_key +)[^;]*;#\\1$5/privkey.pem;#" "$src"
}

create_site() {         # <domain> <blueprint or ""> <template> <backup> <email>
    local domain=$1 bp=$2 tpl=$3 email=$5 folder="${WEB_ROOT}/$1" user cache cert='' url="https://$1" type=production prefix=wp_ bpdb='' bpfolder=''
    if [ -n "$bp" ]; then registry_read "$bp" || return 1; type=dev prefix=$REG_TABLE_PREFIX bpdb=$REG_DB_NAME bpfolder=$REG_DOC_ROOT; fi
    register_new_site "$domain" "$type" "$bp" "$4" "$prefix" || { step_failed "writing the record"; return 1; }
    user=$REG_SITE_USER

    info "Database"
    create_database || { step_failed "creating the database"; return 1; }
    [ -z "$bp" ] || mysqldump_root "$bpdb" | mysql_root "$REG_DB_NAME" || { step_failed "copying the database"; return 1; }

    info "Files"
    mkdir -m 750 "$folder" || { step_failed "creating the folder"; return 1; }
    if [ -n "$bp" ]; then
        # Never copy the blueprint's wp-config.php: the copy would use the blueprint's database.
        as_root tar -C "$bpfolder" --exclude=./wp-config.php -cf - . | tar -C "$folder" -xf - || { step_failed "copying the files"; return 1; }
    else
        download_wordpress "$folder" || { step_failed "downloading WordPress"; return 1; }
    fi

    info "User, PHP and certificate"
    cache="$(setup_cache_login "$user")" || warning "the object cache has no login for this site"
    write_wpconfig "$folder" "$REG_DB_NAME" "$REG_DB_USER" "$DB_PASS" "$REG_TABLE_PREFIX" "$user" "$cache"
    provision_site_user "$domain" "$folder" "$user" || { step_failed "setting up the user and PHP"; return 1; }
    if [ "$tpl" != template_no_ssl.conf ] && ! cert="$(find_certificate "$domain")"; then
        obtain_certificate "$domain" && cert="$(find_certificate "$domain")" \
            || { warning "no certificate, so HTTP only for now. docs/SSL Let's Encrypt.md shows how to add it"; tpl=template_no_ssl.conf; }
    fi
    [ "$tpl" != template_no_ssl.conf ] || url="http://$domain"

    info "WordPress"
    if [ -n "$bp" ]; then
        rebind_urls "$folder" "$bp" "$domain" >/dev/null || { step_failed "changing the address"; return 1; }
        scrub_users "$REG_DB_NAME" "$REG_TABLE_PREFIX" "$((RANDOM % 9900 + 100))" "$WP_USER" "$WP_PASS" "$email" || { step_failed "replacing the users"; return 1; }
        set_indexing "$REG_DB_NAME" "$REG_TABLE_PREFIX" 0
        clear_generated_files "$folder" "$user"
    else
        install_wordpress "$folder" "$user" "$url" "$email" || { step_failed "installing WordPress"; return 1; }
    fi

    info "nginx"
    # First the record, then online: a site that is online must never count as unfinished,
    # because the next try would delete it.
    registry_set "$domain" STATUS active || { step_failed "saving the record"; return 1; }
    site_config "$tpl" "$domain" "$folder" "$user" "$cert" "$bp" | install_site_config "$domain" || { registry_set "$domain" STATUS creating; step_failed "nginx"; return 1; }
    log_operation create-site "$domain${bp:+ (copy of $bp)}"

    # Shown once, and kept in a private file in case the window closes.
    CREDENTIALS_FILE="${APP_HOME}/new-site-$domain.txt"
    ( umask 077; cat > "$CREDENTIALS_FILE" <<TXT
Site:             $url
Log in at:        $url/wp-admin
WordPress admin:  $WP_USER
Password:         $WP_PASS

Files:            $folder
Site user:        $user
Database:         $REG_DB_NAME
Database user:    $REG_DB_USER
Database password: $DB_PASS
TXT
    )
}

needs_value() { [ $# -ge 2 ] || error_exit "$1 needs a value (see --help)"; }

main() {
    local typed='' yes='' tpl=template.conf backup='' from='' vanilla='' bp='' domain email rc a
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) show_help "${BASH_SOURCE[0]}"; exit 0 ;;
            --vanilla) vanilla=1; shift ;;
            --from) needs_value "$@"; from=$2; shift 2 ;;
            --no-cache) tpl=template_no_caching.conf; shift ;;
            --no-ssl) tpl=template_no_ssl.conf; shift ;;
            --admin-email) needs_value "$@"; ADMIN_EMAIL=$2; shift 2 ;;
            --backup) needs_value "$@"; backup=$2; shift 2 ;;
            --yes) yes=1; shift ;;
            -*) error_exit "unknown option: $1 (see --help)" ;;
            *) [ -z "$typed" ] || error_exit "more than one domain given"; typed=$1; shift ;;
        esac
    done
    [ -n "$typed" ] || error_exit "Usage: $0 <domain> [options]   (see --help)"
    refuse_root
    email=${ADMIN_EMAIL:-admin@example.com}

    if [ -z "$vanilla" ]; then
        bp="$(select_blueprint "$from")" || error_exit "there are several blueprints: choose one with --from <domain>"
        [ -z "$bp" ] || registry_exists "$bp" || error_exit "not registered: $bp"
    fi
    domain="$(resolve_site_domain "$typed" "$([ -z "$bp" ] || registry_field "$bp" NAMESPACE)")" \
        || error_exit "'$typed' is not a valid domain. A short name works only with a blueprint that has a NAMESPACE"
    if [ -n "$bp" ]; then : "${backup:=weekly}"; [ "$tpl" != template.conf ] || tpl=template_no_caching.conf; fi
    case "${backup:=daily}" in daily|weekly|monthly|none) ;; *) error_exit "--backup must be daily, weekly, monthly or none" ;; esac

    acquire_lifecycle_lock
    require_mysql_root
    if registry_exists "$domain"; then
        [ "$(registry_field "$domain" STATUS)" = creating ] || error_exit "already registered: $domain"
        warning "$domain was started before and not finished"
        [ -n "$yes" ] || { read -rp "  Remove what was created and start again? [y/N]: " a; [ "$a" = y ] || error_exit "nothing was changed"; }
        REMOVE_FORCE=1 do_remove_site "$domain" || error_exit "could not clean up: see the messages above"
    fi
    check_requirements "$domain" "${WEB_ROOT}/$domain" "$tpl" "$([ -z "$bp" ] || registry_field "$bp" DOC_ROOT)" || error_exit "nothing was created"
    if [ "$tpl" != template_no_ssl.conf ] && ! find_certificate "$domain" >/dev/null; then
        wait_for_dns "$domain" "$yes"; rc=$?
        [ "$rc" != 1 ] || error_exit "nothing was created: run this again when $domain points here, or use --no-ssl"
        [ "$rc" != 2 ] || tpl=template_no_ssl.conf
    fi

    echo "Creating $domain${bp:+ from $bp}"
    create_site "$domain" "$bp" "$tpl" "$backup" "$email" || error_exit "$domain is not finished. Fix the problem above and run the same command again"
    success "Created $domain"
    echo ""; cat "$CREDENTIALS_FILE"; echo ""
    warning "Save these logins, then delete the file: rm $CREDENTIALS_FILE"
    case "$email" in *@example.com) warning "The admin email is $email. Set ADMIN_EMAIL in server.conf, and change this one in the dashboard" ;; esac
}

[ "${BASH_SOURCE[0]}" = "${0}" ] && main "$@"
