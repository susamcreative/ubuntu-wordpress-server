#!/usr/bin/env bash
# lib/: names, wp-config.php, records, users.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
source "$ROOT/apps/lib/common.sh"

for d in example.com sub.example.com a-b.example.co.uk; do assert_allows "valid domain: $d" is_valid_domain "$d"; done
for d in example Example.com ex_ample.com 'a.com;ls' ../a.com; do assert_refuses "not a domain: $d" is_valid_domain "$d"; done

# --- wp-config.php ---
mkdir "$WWW/a.com"
printf '%s\n' '<?php' "define( 'DB_NAME', 'my_db' );" 'define("DB_USER","my_user");' "define( 'DB_PASSWORD', 'p@ss #w0rd!' );" "\$table_prefix  = 'xy_';" > "$WWW/a.com/wp-config.php"
read_wpconfig "$WWW/a.com/wp-config.php"
assert_eq "my_db my_user p@ss #w0rd! localhost xy_" "$WPC_DB_NAME $WPC_DB_USER $WPC_DB_PASSWORD $WPC_DB_HOST $WPC_TABLE_PREFIX" "wp-config.php is read, whatever its quotes"
assert_refuses "a missing wp-config.php is an error" read_wpconfig "$WWW/none/wp-config.php"
set_wpconfig_value "$WWW/a.com" me DB_NAME other; set_wpconfig_value "$WWW/a.com" me NEW_ONE 5
read_wpconfig "$WWW/a.com/wp-config.php"
assert_eq other "$WPC_DB_NAME" "a value can be changed"
assert_eq "define( 'NEW_ONE', '5' );" "$(sed -n 2p "$WWW/a.com/wp-config.php")" "a new value goes to the top"

mv "$WWW/a.com/wp-config.php" "$T/x"; ln -s "$T/x" "$WWW/a.com/wp-config.php"; assert_refuses "a wp-config.php that is a link is not followed" read_wpconfig "$WWW/a.com/wp-config.php"
rm "$WWW/a.com/wp-config.php"; mkfifo "$WWW/a.com/wp-config.php"; assert_refuses "and one that is a pipe does not block" read_wpconfig "$WWW/a.com/wp-config.php"
rm "$WWW/a.com/wp-config.php"; write_wpconfig "$WWW/a.com" db1 u1 "pw" ab_ wp-a-com cachepw
assert_eq "db1|u1|ab_|64|64" "$(php -r 'define("ABSPATH", __DIR__."/"); $c = str_replace("require_once ABSPATH . \x27wp-settings.php\x27;", "", file_get_contents($argv[1])); eval(substr($c, 5)); echo DB_NAME, "|", DB_USER, "|", $table_prefix, "|", strlen(AUTH_KEY), "|", strlen(NONCE_SALT);' "$WWW/a.com/wp-config.php")" "a new wp-config.php is valid PHP"
assert_eq "-rw-------" "$(ls -l "$WWW/a.com/wp-config.php" | cut -c1-10)" "nobody else can read it"

# --- records ---
make_site b.com BACKUP_FREQ=weekly
assert_eq weekly "$(registry_field b.com BACKUP_FREQ)" "a field is read"
cp "$ROOT/apps/sites.d/example.com.conf.example" "$SITES/hand.com.conf"
assert_eq "production daily" "$(registry_field hand.com TYPE) $(registry_field hand.com BACKUP_FREQ)" "comments behind the values do not count"
registry_set hand.com BACKUP_FREQ none
assert_eq "none production" "$(registry_field hand.com BACKUP_FREQ) $(registry_field hand.com TYPE)" "one field is changed, the others stay"
assert_eq "b.com" "$(registry_list BACKUP_FREQ weekly)" "sites are found by a value"
echo 'DB_NAME="$(touch '"$T"'/ran)"' > "$SITES/evil.com.conf"; registry_field evil.com DB_NAME >/dev/null
assert_file_absent "$T/ran" "a record is never executed"
rm "$SITES/evil.com.conf"

# --- one user per site, always ---
assert_eq "wp-shop-example-com" "$(new_site_user shop.example.com)" "the user is named after the domain"
echo wp-shop-example-com >> "$T/users"
assert_eq "wp-shop-example-com-2" "$(new_site_user shop-example.com)" "two similar domains never share a user"
long="$(new_site_user a-very-long-subdomain-name-for-a-client.example.com)"; echo "$long" >> "$T/users"
assert_allows "a long name fits" test "${#long}" -le 32
assert_ne "$long" "$(new_site_user a-very-long-subdomain-name-for-another.example.com)" "and stays unique"

# --- what the records and the server disagree about ---
set_field b.com DB_NAME else_db; mkdir "$WWW/stray.com"; cp "$WWW/a.com/wp-config.php" "$WWW/stray.com/"
rm "$SITES/hand.com.conf"; make_site gone.com; rm -r "$WWW/gone.com"; make_site slow.com STATUS=creating STATUS_SINCE=1000
problems="$(registry_problems)"
assert_contains "$problems" "critical|b.com|DB_NAME is 'else_db'" "a record that names another database"
assert_contains "$problems" "warning|$WWW/stray.com|WordPress without a record" "a site without a record"
assert_contains "$problems" "warning|gone.com|its folder is gone" "a record without a site"
assert_contains "$problems" "warning|slow.com|has been 'creating'" "a script that stopped halfway"
