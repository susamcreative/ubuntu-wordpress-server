#!/usr/bin/env bash
# backup.sh: which sites, what is in an archive, and what happens when something fails.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
start_database
count() { ls "$BACKUPS/$1/" 2>/dev/null | grep -c "$2"; }

make_site day.com; make_site week.com BACKUP_FREQ=weekly; make_site month.com BACKUP_FREQ=monthly; make_site never.com BACKUP_FREQ=none
mkdir -p "$WWW/day.com/wp-content/cache"; echo x > "$WWW/day.com/wp-content/cache/page.html"
run backup daily;   assert_eq "0 1 0 0 0" "$RC $(count day.com _daily_) $(count week.com _daily_) $(count month.com _daily_) $(count never.com _daily_)" "a daily run takes the daily sites"
run backup weekly;  assert_eq "1 1 0 0" "$(count day.com _weekly_) $(count week.com _weekly_) $(count month.com _weekly_) $(count never.com _weekly_)" "a weekly run takes the weekly ones as well"
run backup monthly; assert_eq "1 1 1 0" "$(count day.com _monthly_) $(count week.com _monthly_) $(count month.com _monthly_) $(count never.com _monthly_)" "a monthly run takes all but none"

list="$(tar -tzf "$(archive day.com)")"
assert_contains "$list" "day.com/wp-content/uploads/a.jpg" "an archive holds the files"
assert_contains "$list" "day.com.conf" "the record"
assert_contains "$(tar -xzOf "$(archive day.com)" "$(grep 'sql.gz$' <<<"$list")" | gunzip | tail -2)" "Dump completed" "and the complete database"
assert_not_contains "$list" "cache/page.html" "but not the cache"
assert_eq "-rw-------" "$(ls -l "$(archive day.com)" | cut -c1-10)" "nobody else can read it"
assert_eq "" "$(find "$WWW" -name '*.sql*')" "no database copy is ever in a public folder"
assert_contains "$(tar -tzf "$(ls "$BACKUPS"/registry/*.gz | tail -1)")" "sites.d/day.com.conf" "the records are saved too"

# --- failures ---
sql "DROP DATABASE week_com"; run backup weekly
assert_ne 0 "$RC" "one site that fails makes the run fail"
assert_contains "$OUT" "✓ day.com" "the others are backed up anyway"
assert_eq "" "$(find "$BACKUPS" -name '.tmp*')" "and nothing half-made stays"
sed -i.bak "s/day_com'/else'/" "$WWW/day.com/wp-config.php"; run backup daily; mv "$WWW/day.com/wp-config.php.bak" "$WWW/day.com/wp-config.php"
assert_contains "$OUT" "DB_NAME is 'day_com' in the record but 'else'" "a site whose record is wrong is not backed up silently"

# --- old archives ---
find "$BACKUPS" -name '*.tar.gz' -exec touch -t 202001010000 {} +; newest="$(archive month.com)"
touch -t 202001010000 "$BACKUPS/month.com/month.com_daily_19.01.01_00.00.tar.gz"; touch "$newest"
run backup daily
assert_eq 0 "$(count day.com _daily_20)" "old archives go"
assert_file_present "$newest" "but never the newest one"
find "$BACKUPS/week.com" -name '*.tar.gz' -exec touch -t 202001010000 {} +; run backup weekly
assert_eq 1 "$([ "$(count week.com tar.gz)" -ge 1 ] && echo 1)" "also while new ones fail"

rm "$SITES"/*.conf; run backup daily; assert_ne 0 "$RC" "sites without any record make the run fail"
