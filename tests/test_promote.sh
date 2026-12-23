#!/usr/bin/env bash
# promote-site.sh and setup-staging-nginx.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
start_database
url() { sql "SELECT option_value FROM $(field "$1" DB_NAME).wp_options WHERE option_name='siteurl'"; }

make_site brand.co TYPE=dev; make_site staging.brand.co TYPE=staging PARENT=brand.co DOC_ROOT="$WWW/brand.co/staging" SITE_USER=wp-brand-co
sql "INSERT INTO brand_co.wp_options (option_name, option_value) VALUES
    ('serialized', 'a:2:{s:4:\"home\";s:18:\"https://brand.co/a\";s:1:\"n\";i:5;}'), ('object', 'O:9:\"My_Plugin\":1:{s:3:\"url\";s:16:\"https://brand.co\";}'),
    ('json', '{\"u\":\"https:\\\\\\\\/\\\\\\\\/brand.co\\\\\\\\/b.jpg\"}'), ('encoded', 'r=https%3A%2F%2Fbrand.co%2Fx'), ('others', 'https://brand.com/ https://shop.brand.co https://brand.co.uk www.brand.co')"

# --- it does not start ---
touch "$T/broken/certbot"; run promote-site brand.co brand.com; rm "$T/broken/certbot"
assert_eq "1 active https://brand.co" "$RC $(field brand.co STATUS) $(url brand.co)" "without a certificate nothing changes"

# --- it stops halfway ---
command_ nginx <<<'! grep -qs "root .*/www/brand.com;" "$NGINX_AVAILABLE/brand.com.conf"'; run promote-site brand.co brand.com; command_ nginx <<<'exit 0'
assert_eq "1 active https://brand.co" "$RC $(field brand.co STATUS) $(url brand.co)" "when nginx refuses the new site, the dev site is back"
assert_file_present "$WWW/brand.co/wp-config.php" "in its old folder"
assert_file_absent "$SITES/brand.com.conf" "without a record of the new one"

command_ mktemp <<<'case "$*" in *sites.d/.brand.com.*) exit 1 ;; esac; exec /usr/bin/mktemp "$@"'; run promote-site brand.co brand.com; rm "$T/bin/mktemp"
assert_eq "1 active https://brand.co" "$RC $(field brand.co STATUS) $(url brand.co)" "when the new record cannot be written, too"
assert_file_absent "$NGINX_AVAILABLE/brand.com.conf" "and the new domain is not online"

# --- it works ---
run promote-site brand.co brand.com
assert_eq "0 active production daily" "$RC $(field brand.com STATUS) $(field brand.com TYPE) $(field brand.com BACKUP_FREQ)" "the dev site is the production site now"
assert_file_absent "$SITES/brand.co.conf" "the dev record is gone"
assert_eq "https://brand.com" "$(url brand.com)" "the address is changed"
value() { sql "SELECT option_value FROM brand_co.wp_options WHERE option_name='$1'"; }
assert_eq "https://brand.com/a" "$(php -r 'echo unserialize($argv[1])["home"];' "$(value serialized)")" "also inside serialized settings"
assert_contains "$(value object)" 's:17:"https://brand.com"' "and in objects of plugins that are not loaded"
assert_contains "$(value json)$(value encoded)" 'brand.com' "in JSON"
assert_contains "$(value encoded)" '%2Fbrand.com%2F' "and in encoded addresses"
assert_eq "https://brand.com/ https://shop.brand.co https://brand.co.uk www.brand.com" "$(value others)" "but other sites with a similar name are not"
assert_eq 1 "$(sql "SELECT option_value FROM brand_co.wp_options WHERE option_name='blog_public'")" "search engines may come"
assert_not_contains "$(cat "$WWW/brand.com/wp-config.php")" "'old'" "cached objects of the dev site are left behind"
assert_grep "return 301 https://brand.com" "$NGINX_AVAILABLE/brand.co.conf" "the dev domain sends visitors on"
assert_grep "brand.com/wp-cron.php" "$CRON_DIR/wp-brand-co" "the scheduled tasks follow"
assert_eq "brand.com $WWW/brand.com/staging" "$(field staging.brand.co PARENT) $(field staging.brand.co DOC_ROOT)" "a staging copy inside moves along"
assert_grep "root $WWW/brand.com/staging/" "$NGINX_AVAILABLE/staging.brand.co.conf" "and stays online"
rm "$SITES/staging.brand.co.conf"; rm -r "$WWW/brand.com/staging"; run remove-site --force --database --files brand.com
assert_file_absent "$NGINX_AVAILABLE/brand.co.conf" "removing the site ends the redirect"

# --- staging ---
make_site shop.com; copy="$WWW/shop.com/staging"; mkdir -p "$copy"; echo '<?php' > "$copy/wp-load.php"; cp "$WWW/shop.com/wp-config.php" "$copy/"
run setup-staging-nginx staging.shop.com
assert_ne 0 "$RC" "a copy that still uses the live database is refused"
assert_contains "$OUT" "live database of shop.com" "with the reason"
for bad in mysql nobodys_db; do
    sed "s/'shop_com'/'$bad'/" "$WWW/shop.com/wp-config.php" > "$copy/wp-config.php"; run setup-staging-nginx staging.shop.com
    assert_eq "1 " "$RC $(field staging.shop.com TYPE)" "a copy that names the database $bad is refused"
done
sed "s/'shop_com'/'copy_db'/; s/'u_shop_com'/'root'/" "$WWW/shop.com/wp-config.php" > "$copy/wp-config.php"; run setup-staging-nginx staging.shop.com; assert_ne 0 "$RC" "and one that names the database's own user root"
sql "CREATE DATABASE copy_db; GRANT ALL ON copy_db.* TO 'u_shop_com'@'localhost'"
sed "s/'shop_com'/'copy_db'/" "$WWW/shop.com/wp-config.php" > "$copy/wp-config.php"; run setup-staging-nginx staging.shop.com
assert_eq "0 staging copy_db shop.com none" "$RC $(field staging.shop.com TYPE) $(field staging.shop.com DB_NAME) $(field staging.shop.com PARENT) $(field staging.shop.com BACKUP_FREQ)" "a good copy is registered"
assert_eq "$(field shop.com SITE_USER)" "$(field staging.shop.com SITE_USER)" "it runs as the same user as its site"
assert_grep "X-Robots-Tag \"noindex" "$NGINX_AVAILABLE/staging.shop.com.conf" "and is hidden from search engines"
assert_grep "root $copy;" "$NGINX_AVAILABLE/staging.shop.com.conf" "nginx serves the folder of the copy"
