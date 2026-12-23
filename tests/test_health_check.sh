#!/usr/bin/env bash
# health-check.sh and list-sites.sh: they notice what is wrong, and alerts arrive.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
start_database
make_site ok.com CREATED="$(date +%F)"; certificate ok.com "ok.com"; echo "ssl_certificate $LETSENCRYPT_LIVE/ok.com/fullchain.pem;" >> "$NGINX_AVAILABLE/ok.com.conf"
touch "$PHP_ETC/8.5/fpm/pool.d/wp-ok-com.conf"; run backup daily
found() { run health-check --quiet; assert_contains "$OUT" "$1" "$2"; }       # <text> <label>

run health-check
assert_eq 0 "$RC" "a healthy server has no problems"
run health-check --quiet; assert_eq "" "$OUT" "and --quiet says nothing"

DISK=95 found "disk /: 95% full" "a disk that is nearly full"
touch "$T/broken/systemctl";    found "mariadb: not running" "a service that stopped"; assert_contains "$OUT" "php8.5-fpm: not running" "the PHP version that sites use"; rm "$T/broken/systemctl"
touch "$T/broken/nginx";        found "nginx configuration: has an error" "an error in nginx's configuration";   rm "$T/broken/nginx"
touch "$T/broken/valkey-cli";   found "object cache: does not answer" "an object cache that does not answer";    rm "$T/broken/valkey-cli"
touch "$T/broken/site";         found "ok.com: does not answer" "a site that is down";                            rm "$T/broken/site"
touch "$T/broken/https";        found "ok.com: does not answer" "a site whose HTTPS is broken while HTTP redirects"; rm "$T/broken/https"
echo "Failed to renew certificate ok.com" > "$T/certbot/letsencrypt.log.3"; found "certificate renewal: failed" "a certificate that could not be renewed"
touch -t 202001010000 "$T/certbot/letsencrypt.log.3"
certificate ok.com ok.com "2020-01-01 00:00:00Z"; found "certificate has expired" "an expired certificate"
certificate ok.com ok.com "$(date -d '-121 hours ago' '+%Y-%m-%d %H:%M:%S' 2>/dev/null || python3 -c 'import datetime as D; print(D.datetime.now()+D.timedelta(hours=121))')"; found "expires in 5 days" "one that expires soon"; certificate ok.com ok.com
echo "define( 'DB_PASSWORD', 'secret' );" > "$T/x"; sed -i.bak "s/'secret'/'wrong'/" "$WWW/ok.com/wp-config.php"; found "cannot log in to its database" "a site that cannot log in to its database"; mv "$WWW/ok.com/wp-config.php.bak" "$WWW/ok.com/wp-config.php"
for i in $(seq 12); do echo "$(date '+%Y/%m/%d %H:%M:%S') [error] x"; done > "$APP_HOME/logs/ok.com.error.log"; echo "2020/01/01 00:00:00 [error] old" >> "$APP_HOME/logs/ok.com.error.log"
found "12 errors in the last 24 hours" "errors, but only those of today"; rm "$APP_HOME/logs/ok.com.error.log"
touch -t 202001010000 "$(archive ok.com)"; found "days old, and it should be daily" "a backup that is too old"
rm "$(archive ok.com)"; run health-check --quiet; assert_eq "" "$OUT" "a site from today needs no backup yet"
set_field ok.com CREATED 2020-01-01; found "has never been backed up" "a site that was never backed up"; run backup daily
touch -t 202001010000 "$BACKUPS"/registry/*; found "backup job: has not run" "a backup job that stopped"; run backup daily
mkdir -p "$APP_HOME/logs/security-reports"; touch -t 202001010000 "$APP_HOME/logs/security-reports/latest.json"; found "security scan: has not run" "a security scan that stopped"; rm -r "$APP_HOME/logs/security-reports"
mkdir "$WWW/stray.com"; cp "$WWW/ok.com/wp-config.php" "$WWW/stray.com/"; found "WordPress without a record" "a site without a record"; rm -r "$WWW/stray.com"

# --- alerts ---
sent() { wc -l < "$T/webhooks" 2>/dev/null | tr -d ' '; }
echo 'WEBHOOK_URL="http://hook"' > "$APP_HOME/apps/server.conf"
run health-check; assert_file_absent "$T/webhook" "nothing is sent while all is well"
touch "$T/broken/site" "$T/broken/webhook"; run health-check; assert_file_absent "$T/webhook" "(the receiver is down)"
rm "$T/broken/webhook"; run health-check
assert_eq "1 critical ok.com" "$(sent) $(php -r '$j = json_decode(file_get_contents($argv[1]), true); echo $j["issues"][0]["severity"], " ", $j["issues"][0]["resource"];' "$T/webhook")" "an alert that did not arrive is sent again, as valid JSON"
run health-check; assert_eq 1 "$(sent)" "the same problem is not sent twice"
rm "$T/broken/site"; run health-check; touch "$T/broken/site"; run health-check; assert_eq 2 "$(sent)" "a problem that comes back is sent at once"; rm "$T/broken/site"
run health-check --force; assert_eq 3 "$(sent)" "--force always sends"

# --- list-sites.sh ---
run list-sites; assert_contains "$OUT" "ok.com" "the list has every site"; assert_contains "$OUT" "daily/0d" "with its last backup"
run list-sites ok.com; assert_contains "$OUT" "wp-ok-com" "and everything about one site"
