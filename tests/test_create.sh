#!/usr/bin/env bash
# create-site.sh: an empty WordPress, and a copy of a blueprint.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
start_database

run create-site new.com --yes --admin-email me@new.com
assert_eq 0 "$RC" "an empty WordPress is created"
assert_eq "active production daily" "$(field new.com STATUS) $(field new.com TYPE) $(field new.com BACKUP_FREQ)" "its record is complete"
assert_contains "$(cat "$WWW/new.com/installed")" "me@new.com" "WordPress is installed, not left open for a stranger"
db="$(field new.com DB_NAME)"; user="$(field new.com DB_USER)"
assert_eq 1 "$(sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$db'")" "it has a database"
assert_grep "define\( 'DB_NAME', '$db'" "$WWW/new.com/wp-config.php" "wp-config.php names it"
assert_grep "run/php/wp-new-com.sock" "$NGINX_AVAILABLE/new.com.conf" "nginx uses the site's own PHP"
assert_grep "live/new.com/fullchain.pem" "$NGINX_AVAILABLE/new.com.conf" "and its certificate"
assert_file_present "$PHP_ETC/8.5/fpm/pool.d/wp-new-com.conf" "the site has its own PHP pool"
assert_grep "wp-new-com .*new.com/wp-cron.php" "$CRON_DIR/wp-new-com" "and its scheduled tasks"
assert_grep "^user wp-new-com .*~wp-new-com:\*" "$CACHE_ACL" "and its own login to the object cache" 2>/dev/null
assert_contains "$OUT" "Password:" "the login is shown"
run create-site new.com --yes; assert_ne 0 "$RC" "a registered site is never created again"

# --- nothing is overwritten ---
mkdir "$WWW/mine.com"; echo mine > "$WWW/mine.com/index.php"
run create-site mine.com --yes; assert_ne 0 "$RC" "a folder that is there already is refused"
assert_eq mine "$(cat "$WWW/mine.com/index.php")" "and stays as it was"
assert_file_absent "$SITES/mine.com.conf" "without leaving a record"

# --- a step fails, and the same command starts over ---
touch "$T/broken/php-fpm8.5"; run create-site half.com --yes; rm "$T/broken/php-fpm8.5"
assert_ne 0 "$RC" "a failed step is reported"
assert_eq creating "$(field half.com STATUS)" "the record says that the site is not finished"
first="$(field half.com DB_NAME)"; run create-site half.com --yes
assert_eq "0 active" "$RC $(field half.com STATUS)" "running it again finishes the site"
assert_eq 0 "$(sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$first'")" "and nothing of the first try is left"

command_ nginx <<<'[ ! -e "$NGINX_AVAILABLE/late.com.conf" ]'; run create-site late.com --yes; command_ nginx <<<'exit 0'
assert_eq "1 creating" "$RC $(field late.com STATUS)" "a site that nginx refuses is not finished"
assert_file_absent "$NGINX_AVAILABLE/late.com.conf" "and nginx is as before"
run create-site x.com --from; assert_contains "$OUT" "--from needs a value" "an option without its value is an error"

# --- no certificate ---
touch "$T/broken/certbot"; run create-site plain.com --yes; rm "$T/broken/certbot"
assert_eq 0 "$RC" "without a certificate the site starts with HTTP"
assert_not_contains "$(cat "$NGINX_AVAILABLE/plain.com.conf")" "listen 443" "and nginx does not look for one"

# --- a copy of a blueprint ---
make_site blueprint.dev.example.com TYPE=blueprint PROTECTED=true NAMESPACE=dev.example.com
certificate dev.example.com "*.dev.example.com"
bp="$(field blueprint.dev.example.com DB_NAME)"
sql "INSERT INTO $bp.wp_options (option_name, option_value) VALUES ('snippet', 'add_action( \\'wp_head\\', x ); \`wp_\`'); CREATE TABLE $bp.wp_users (ID INT, user_login VARCHAR(60), user_pass VARCHAR(60), user_nicename VARCHAR(60), user_email VARCHAR(60), user_registered DATETIME, user_status INT, display_name VARCHAR(60)); CREATE TABLE $bp.wp_usermeta (umeta_id INT PRIMARY KEY AUTO_INCREMENT, user_id INT, meta_key VARCHAR(60), meta_value TEXT); INSERT INTO $bp.wp_users (ID, user_login) VALUES (1, 'old-admin')"
printf '%s\n' "server_name blueprint.dev.example.com;" "root $WWW/blueprint.dev.example.com;" "  fastcgi_pass unix:/run/php/wp-blueprint-dev-example-com.sock;" "# own rule" > "$NGINX_AVAILABLE/blueprint.dev.example.com.conf"
run create-site client --yes; c=client.dev.example.com
assert_eq "0 active dev weekly" "$RC $(field $c STATUS) $(field $c TYPE) $(field $c BACKUP_FREQ)" "a short name makes a copy of the blueprint"
db="$(field $c DB_NAME)"; p="$(field $c TABLE_PREFIX)"
assert_eq "https://$c" "$(sql "SELECT option_value FROM $db.${p}options WHERE option_name='siteurl'")" "it has its own address"
assert_eq "add_action( 'wp_head', x ); \`wp_\`" "$(sql "SELECT option_value FROM $db.${p}options WHERE option_name='snippet'")" "and everything else is copied exactly"
assert_eq 0 "$(sql "SELECT COUNT(*) FROM $db.${p}users WHERE user_login='old-admin'")" "the blueprint's users are gone"
assert_eq "picture of blueprint.dev.example.com" "$(cat "$WWW/$c/wp-content/uploads/a.jpg")" "the files are copied"
assert_not_contains "$(cat "$WWW/$c/wp-config.php")" "$bp'" "but not the wp-config.php, which names the blueprint's database"
assert_grep "own rule" "$NGINX_AVAILABLE/$c.conf" "the blueprint's own nginx rules come along"
assert_grep "run/php/wp-client-dev-example-com.sock" "$NGINX_AVAILABLE/$c.conf" "with the copy's own PHP"
assert_eq "https://blueprint.dev.example.com" "$(sql "SELECT option_value FROM $bp.wp_options WHERE option_name='siteurl'")" "the blueprint itself is unchanged"
run create-site other.com --vanilla --yes; assert_eq "0 production" "$RC $(field other.com TYPE)" "--vanilla makes an empty WordPress anyway"
