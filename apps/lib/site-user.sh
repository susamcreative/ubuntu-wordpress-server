#!/usr/bin/env bash
#
# site-user.sh — one system user per website
#
# A site's files belong to its own user, and its PHP runs as that user. A break-in through
# one site's plugin then cannot reach another site, the backups or these scripts. nginx is a
# member of the site's group, so it can read the files it serves.
# The same steps by hand: docs/Site Users.md.
#

: "${PHP_VERSION:=8.5}"        # of new sites; server.conf can change it
: "${PHP_ETC:=/etc/php}"
: "${CRON_DIR:=/etc/cron.d}"
: "${CACHE_ACL:=/etc/valkey/users.acl}"

# A user name that is still free: wp-example-com for example.com. Linux allows 32 characters,
# so a long name is cut. When the name is taken (shop.example.com and shop-example.com would
# both be wp-shop-example-com), it ends in a number: two sites must never share a user.
new_site_user() {       # <domain>
    local base name n=1; base="wp-$(tr -c 'a-z0-9\n' '-' <<<"$1" | cut -c1-28)"; name=$base
    while id "$name" >/dev/null 2>&1 || [ -n "$(registry_list SITE_USER "$name")" ]; do n=$((n+1)); name="${base:0:29}-$n"; done
    printf '%s\n' "$name"
}

is_valid_site_user() { [ "${#1}" -le 32 ] && [[ "$1" =~ ^wp-[a-z0-9][a-z0-9-]*$ ]]; }

create_site_user() {    # <user>
    id "$1" >/dev/null 2>&1 || as_root adduser --disabled-password --gecos "" "$1" >/dev/null || return 1
    as_root usermod -aG "$1" www-data
}

write_php_pool() {      # <user>
    local pool="${PHP_ETC}/${PHP_VERSION}/fpm/pool.d/$1.conf"
    sed "s/_siteuser_/$1/g" "${TEMPLATE_DIR}/php-pool.conf" | as_root tee "$pool" >/dev/null || return 1
    as_root "php-fpm$PHP_VERSION" -t >/dev/null 2>&1 || { as_root rm -f "$pool"; warning "PHP rejected the pool of $1"; return 1; }
    as_root systemctl reload-or-restart "php$PHP_VERSION-fpm"
}

# Let the site ask for its page cache to be cleared. nginx owns the cache files.
setup_cache_purge() {   # <domain> <user>
    as_root mkdir -p "${CACHE_ROOT}/$1" "${PURGE_ROOT}/$1/zone" \
        && as_root chown www-data:www-data "${CACHE_ROOT}/$1" && as_root chown -R "$2:$2" "${PURGE_ROOT}/$1" \
        && as_root chmod 700 "${CACHE_ROOT}/$1" "${PURGE_ROOT}/$1" \
        && as_root systemctl enable -q --now "wp-cache-purge@$1.path"
}

# WordPress's scheduled tasks, run by the system instead of by visitors.
write_site_cron() {     # <folder> <user>
    printf '*/5 * * * * %s /usr/bin/php%s %s/wp-cron.php >/dev/null 2>&1\n' "$2" "$PHP_VERSION" "$1" | as_root tee "${CRON_DIR}/$2" >/dev/null
}

# The site's user owns everything, nginx reads through the group, nobody else gets in.
set_site_permissions() {    # <folder> <user>
    as_root chown -R "$2:$2" "$1" && as_root find "$1" -type d -exec chmod 750 {} + && as_root find "$1" -type f -exec chmod 640 {} + \
        && as_root find "$1" -name wp-config.php -type f -exec chmod 600 {} +
}

# Give a site its own login to the object cache, which can only use keys that start with the
# site's name. Prints the password, or nothing on a server without the object cache.
setup_cache_login() {   # <user>
    as_root test -f "$CACHE_ACL" || return 0
    local pass; pass="$(random_text 32)"
    remove_cache_login "$1"
    printf 'user %s on >%s ~%s:* resetchannels +@all -@admin -@dangerous +info +flushdb\n' "$1" "$pass" "$1" | as_root tee -a "$CACHE_ACL" >/dev/null \
        && as_root systemctl restart valkey-server && printf '%s\n' "$pass"
}
remove_cache_login() { ! as_root test -f "$CACHE_ACL" || as_root sed -i "/^user $1 /d" "$CACHE_ACL"; }     # <user>

provision_site_user() {     # <domain> <folder> <user>
    is_valid_site_user "$3" || { warning "not a valid user name for a site: $3"; return 1; }
    create_site_user "$3" && set_site_permissions "$2" "$3" && write_php_pool "$3" && setup_cache_purge "$1" "$3" && write_site_cron "$2" "$3"
}

# Remove what provision_site_user made. A staging copy inside a site runs as the same user,
# so the user goes with the last site that needs it.
remove_site_user() {        # <domain> <user>
    local pool v
    as_root systemctl disable -q --now "wp-cache-purge@$1.path" 2>/dev/null
    as_root rm -rf "${PURGE_ROOT:?}/${1:?}"
    is_valid_site_user "$2" || return 0
    if [ -n "$(registry_list SITE_USER "$2" | grep -vxF "$1")" ]; then info "User $2 kept: another site runs as it"; return 0; fi
    as_root rm -f "${CRON_DIR}/$2"
    for pool in "$PHP_ETC"/*/fpm/pool.d/"$2.conf"; do       # the site may use an older version
        [ -f "$pool" ] || continue
        v="${pool#"$PHP_ETC"/}"; as_root rm -f "$pool"; as_root systemctl reload-or-restart "php${v%%/*}-fpm"
    done
    remove_cache_login "$2"
    as_root gpasswd -d www-data "$2" >/dev/null 2>&1        # a group that has members stays
    ! id "$2" >/dev/null 2>&1 || as_root deluser --quiet --remove-home "$2" >/dev/null 2>&1 || warning "user $2 not removed"
    ! getent group "$2" >/dev/null 2>&1 || as_root delgroup --quiet "$2" >/dev/null 2>&1
    log_operation remove-user "$2 ($1)"
}
