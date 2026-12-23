#!/usr/bin/env bash
#
# server.sh — a pretend server in a temporary folder, for the tests
#
# The scripts run exactly as on a real server, with a real database of their own. Only the
# commands that would change this computer (nginx, systemctl, adduser, certbot and so on) are
# stand-ins, which do nothing or note what they were asked. A file in $T/broken/ with the
# name of a command makes that command fail.
#
# A certificate is a text file here: its names on the first line, its last day on the second.
#

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "$ROOT/tests/lib/assert.sh"
T="$(mktemp -d)" && [ -d "$T" ] || { echo "cannot make a temporary folder"; trap - EXIT; exit 1; }
T="$(cd -- "$T" && pwd -P)"

export NO_SUDO=1 APP_HOME="$T/home" NGINX_AVAILABLE="$T/nginx/sites-available" NGINX_ENABLED="$T/nginx/sites-enabled"
export LETSENCRYPT_LIVE="$T/live" PHP_ETC="$T/php" CRON_DIR="$T/cron" CACHE_ACL="$T/users.acl" CERTBOT_LOGS="$T/certbot"
WWW="$APP_HOME/www" SITES="$APP_HOME/apps/sites.d" BACKUPS="$APP_HOME/backups"
mkdir -p "$APP_HOME"/{www,cache,purge,logs,backups,apps/sites.d} "$NGINX_ENABLED" "$LETSENCRYPT_LIVE" "$PHP_ETC/8.5/fpm/pool.d" "$CRON_DIR" "$T/certbot" "$T/bin" "$T/broken" "$T/tmp"
export TMPDIR="$T/tmp"
cp -R "$ROOT/apps/templates" "$APP_HOME/apps/"; cp -R "$ROOT/nginx/sites-available" "$NGINX_AVAILABLE"

_client="$(command -v mariadb || command -v mysql)" _dump="$(command -v mariadb-dump || command -v mysqldump)" _mysql_only="$(command -v mariadb-dump >/dev/null || echo --set-gtid-purged=OFF)" _openssl="$(command -v openssl)" _curl="$(command -v curl)"
export T
command_() { { echo '#!/bin/bash'; echo "[ ! -e \"\$T/broken/$1\" ] || exit 1"; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
for c in systemctl chown usermod gpasswd delgroup nginx php-fpm8.5; do command_ $c <<<'exit 0'; done
command_ adduser  <<<'for u; do :; done; echo "$u" >> "$T/users"'
command_ deluser  <<<'for u; do :; done; sed -i.bak "/^$u$/d" "$T/users"'
command_ id       <<<'case "$1" in wp-*) grep -qx "$1" "$T/users" 2>/dev/null ;; *) /usr/bin/id "$@" ;; esac'
command_ getent   <<<'[ "$1" != group ]'
command_ php8.5   <<<'exec php "$@"'
command_ valkey-cli <<<'echo PONG'
command_ df       <<<'echo head; echo "disk 100000 10000 90000 ${DISK:-10}% /"'
command_ mariadb  <<<'case "$1" in --defaults-extra-file=*) f=$1; shift; exec '"$_client"' "$f" --socket="$T/db/s" "$@" ;; esac; exec '"$_client"' --no-defaults --socket="$T/db/s" -u root "$@"'
command_ mariadb-dump <<<'case "$1" in --defaults-extra-file=*) o="$1 --no-tablespaces"; shift ;; *) o="--no-defaults -u root" ;; esac; exec '"$_dump"' $o '"$_mysql_only"' --socket="$T/db/s" "$@"'
command_ certbot <<'E'
case "$1" in
    delete) rm -r "$LETSENCRYPT_LIVE/$3" ;;
    certonly) names=''; while [ $# -gt 0 ]; do [ "$1" != -d ] || names="$names $2"; shift; done; set -- $names; mkdir -p "$LETSENCRYPT_LIVE/$1"; printf '%s\n2099-01-01 00:00:00Z\n' "$*" > "$LETSENCRYPT_LIVE/$1/fullchain.pem" ;;
esac
E
{ echo '#!/bin/bash'; echo "real=$_openssl"; cat <<'E'; } > "$T/bin/openssl"
case "$*" in x509*) ;; *) exec "$real" "$@" ;; esac
for a; do [ "$p" != -in ] || file=$a; p=$a; done
{ read -r names; read -r end; } < "$file" || exit 1
case "$*" in
    *-checkhost*) for n in $names; do [ "$n" != "$p" ] && [ "$n" != "*.${p#*.}" ] || { echo "Hostname $p does match certificate"; exit; }; done; echo "Hostname $p does NOT match certificate" ;;
    *-enddate*) echo "notAfter=$end" ;;
    *) for n in $names; do printf 'DNS:%s, ' "$n"; done ;;
esac
E
chmod +x "$T/bin/openssl"
# WordPress in small: enough for create-site.sh to download and install.
mkdir -p "$T/wp/wordpress/wp-admin/includes" "$T/wp/wordpress/wp-includes"
echo "<?php define('ABSPATH', __DIR__.'/'); function update_option(\$a, \$b) {} function delete_option(\$a) {}" > "$T/wp/wordpress/wp-load.php"
echo '<?php function wp_install($t, $u, $m) { file_put_contents(ABSPATH."installed", "$u $m"); return ["user_id" => 1]; }' > "$T/wp/wordpress/wp-admin/includes/upgrade.php"
echo "<?php \$wp_version = '9.9';" > "$T/wp/wordpress/wp-includes/version.php"
tar -czf "$T/wp.tgz" -C "$T/wp" wordpress
command_ curl <<'E'
for a; do [ "$p" != -o ] || out=$a; p=$a; done
case "$*" in
    *latest.tar.gz.sha1) openssl sha1 -r "$T/wp.tgz" | cut -d' ' -f1 ;;
    *latest.tar.gz) cp "$T/wp.tgz" "$out" ;;
    *--data-binary*) cat > "$T/webhook.new"; [ ! -e "$T/broken/webhook" ] && mv "$T/webhook.new" "$T/webhook" && echo x >> "$T/webhooks" ;;
    *http_code*) if [ -e "$T/broken/site" ]; then printf 000; elif [ -e "$T/broken/https" ]; then case "$*" in *https://*) printf 502 ;; *) printf 301 ;; esac; else printf 200; fi ;;
esac
E
# "date -d" for systems without GNU date (a Mac)
date -d '1 hour ago' >/dev/null 2>&1 || command_ date <<'E'
[ "$1" = -d ] || exec /bin/date "$@"
exec python3 -c 'import sys,re,datetime as D
s,f=sys.argv[1],sys.argv[2][1:]; m=re.match(r"(\d+) hours ago",s)
t=D.datetime.now()-D.timedelta(hours=int(m[1])) if m else D.datetime.fromisoformat(s.replace("Z","+00:00"))
print(int(t.timestamp()) if f=="%s" else t.strftime(f))' "$2" "$3"
E
export PATH="$T/bin:$PATH"
: > "$T/users"; : > "$CACHE_ACL"

# --- the database -------------------------------------------------------------------

start_database() {
    mkdir "$T/db"
    if command -v mariadbd >/dev/null 2>&1; then
        mariadb-install-db --datadir="$T/db/data" --auth-root-authentication-method=normal --skip-test-db >/dev/null 2>&1
        mariadbd --no-defaults --datadir="$T/db/data" --socket="$T/db/s" --skip-networking >/dev/null 2>&1 &
    else
        mysqld --no-defaults --initialize-insecure --datadir="$T/db/data" >/dev/null 2>&1
        mysqld --no-defaults --datadir="$T/db/data" --socket="$T/db/s" --skip-networking --mysqlx=0 >/dev/null 2>&1 &
    fi
    _db_pid=$!; local i; for i in $(seq 1 100); do mariadb -e 'SELECT 1' >/dev/null 2>&1 && return 0; sleep 0.2; done
    fail "the test database did not start"; exit 1
}
export SRDB_SOCKET="$T/db/s"        # srdb.php connects by itself
sql() { mariadb -N -e "$1" 2>/dev/null; }
_cleanup() { [ -z "${_db_pid:-}" ] || { kill "$_db_pid"; wait "$_db_pid" 2>/dev/null; }; rm -rf "${T:?}"; }

# --- making and running -------------------------------------------------------------

run() { OUT="$(bash "$ROOT/apps/$1.sh" "${@:2}" 2>&1 </dev/null)"; RC=$?; return $RC; }     # <script> [arguments] — sets OUT and RC
field() { sed -n "s/^$2=\"\([^\"]*\)\".*/\1/p" "$SITES/$1.conf" 2>/dev/null; }                     # <domain> <KEY>
set_field() { sed -i.bak "s#^$2=.*#$2=\"$3\"#" "$SITES/$1.conf"; rm "$SITES/$1.conf.bak"; }   # <domain> <KEY> <value>
certificate() { mkdir -p "$LETSENCRYPT_LIVE/$1"; printf '%s\n%s\n' "$2" "${3:-2099-01-01 00:00:00Z}" > "$LETSENCRYPT_LIVE/$1/fullchain.pem"; }    # <folder> <names> [end]
archive() { ls "$BACKUPS/$1/$1"_*.tar.gz | tail -1; }                                       # <domain> — its newest backup

# A complete site: record, database with one table, user, files, nginx configuration.
make_site() {   # <domain> [KEY=value ...]
    local d=$1 kv db user folder="$WWW/$1"; shift
    db="$(tr -c 'a-z0-9\n' _ <<<"$d")" user="$(cut -c1-30 <<<"u_$db")"
    cp "$ROOT/apps/sites.d/example.com.conf.example" "$SITES/$d.conf"
    set_field "$d" DB_NAME "$db"; set_field "$d" DB_USER "$user"; set_field "$d" DOC_ROOT "$folder"; set_field "$d" SITE_USER "wp-$(tr . - <<<"$d")"
    for kv; do set_field "$d" "${kv%%=*}" "${kv#*=}"; done
    db="$(field "$d" DB_NAME)" user="$(field "$d" DB_USER)" folder="$(field "$d" DOC_ROOT)"; field "$d" SITE_USER >> "$T/users"
    sql "CREATE DATABASE IF NOT EXISTS $db; CREATE TABLE $db.wp_options (option_id INT PRIMARY KEY AUTO_INCREMENT, option_name VARCHAR(64), option_value TEXT);
         CREATE TABLE $db.wp_orders (v VARCHAR(60)); INSERT INTO $db.wp_orders VALUES ('$d'); INSERT INTO $db.wp_options (option_name, option_value) VALUES ('siteurl', 'https://$d'), ('blog_public', '0');
         CREATE USER IF NOT EXISTS '$user'@'localhost' IDENTIFIED BY 'secret'; GRANT ALL ON $db.* TO '$user'@'localhost'"
    mkdir -p "$folder/wp-content/uploads"; echo '<?php' > "$folder/wp-load.php"; echo "picture of $d" > "$folder/wp-content/uploads/a.jpg"
    printf "<?php\ndefine( 'DB_NAME', '%s' );\ndefine( 'DB_USER', '%s' );\ndefine( 'DB_PASSWORD', 'secret' );\ndefine( 'WP_CACHE_KEY_SALT', 'old' );\n\$table_prefix = 'wp_';\n" "$db" "$user" > "$folder/wp-config.php"
    echo "server { server_name $d; root $folder/; }" > "$NGINX_AVAILABLE/$d.conf"; ln -sf "$NGINX_AVAILABLE/$d.conf" "$NGINX_ENABLED/$d"
}
orders() { sql "SELECT v FROM $(field "$1" DB_NAME).wp_orders" | tr '\n' ';'; }              # <domain>
