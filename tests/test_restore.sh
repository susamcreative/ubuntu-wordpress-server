#!/usr/bin/env bash
# restore-backup.sh: it brings a site back completely, or it changes nothing.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
start_database
change() { sql "INSERT INTO $(field "$1" DB_NAME).wp_orders VALUES ('later')"; echo later > "$WWW/$1/later.txt"; }     # <domain>
as_changed() {      # <domain> <label> — the site is what it was after "change"
    assert_eq "1 $1;later; later" "$RC $(orders "$1") $(cat "$WWW/$1/later.txt" 2>&1)" "$2: nothing was changed"
}
rebuild() {         # <domain> <command that changes the folder $T/a> — a changed copy of the backup, in $BAD
    rm -rf "$T/a"; mkdir "$T/a"; tar -xzf "$(archive "$1")" -C "$T/a"; ( cd "$T/a" && eval "$2" ); BAD="$T/$1_daily_26.01.01_00.00.tar.gz"; tar -czf "$BAD" -C "$T/a" $(ls "$T/a")
}

# --- back to the backup ---
make_site shop.com; run backup daily; change shop.com
run restore-backup --yes shop.com "$(archive shop.com)"
assert_eq "0 shop.com;" "$RC $(orders shop.com)" "the database is as in the backup"
assert_file_absent "$WWW/shop.com/later.txt" "and so are the files"
assert_eq later "$(cat "$BACKUPS"/shop.com/pre-restore/files_*/later.txt)" "the files from before are kept"
assert_contains "$(gunzip -c "$BACKUPS"/shop.com/pre-restore/*.sql.gz)" "later" "and so is the database"
change shop.com; run restore-backup --yes --database-only shop.com "$(archive shop.com)"
assert_eq "0 shop.com; later" "$RC $(orders shop.com) $(cat "$WWW/shop.com/later.txt")" "--database-only leaves the files"
change shop.com; run restore-backup --yes --files-only shop.com "$(archive shop.com)"
assert_eq "0 shop.com;later;" "$RC $(orders shop.com)" "--files-only leaves the database"
echo "// new login" >> "$WWW/shop.com/wp-config.php"; run restore-backup --yes shop.com "$(archive shop.com)"
assert_grep "new login" "$WWW/shop.com/wp-config.php" "the current wp-config.php stays: it has the logins that work"

# --- a removed site ---
certificate shop.com "shop.com www.shop.com"; run remove-site --force --database --files shop.com
run restore-backup --yes shop.com "$(archive shop.com)"
assert_eq "0 active shop.com;" "$RC $(field shop.com STATUS) $(orders shop.com)" "a removed site comes back from its backup alone"
assert_eq "picture of shop.com" "$(cat "$WWW/shop.com/wp-content/uploads/a.jpg")" "with its files"
assert_eq 1 "$(mariadb --defaults-extra-file=<(printf '[client]\nuser=u_shop_com\npassword=secret\n') -N -e "SELECT COUNT(*) FROM shop_com.wp_orders")" "and can log in to its database"
assert_grep "run/php/wp-shop-com.sock" "$NGINX_AVAILABLE/shop.com.conf" "nginx serves it"
assert_file_present "$PHP_ETC/8.5/fpm/pool.d/wp-shop-com.conf" "with its own PHP"

# --- what must not happen ---
make_site a.com; make_site b.com; run backup daily; change a.com; change b.com
run restore-backup --yes a.com "$(archive b.com)";                              as_changed a.com "the backup of another site"
rebuild a.com 'f=$(ls *.sql.gz); gunzip $f; f=${f%.gz}; head -40 $f > x; mv x $f; gzip $f'
run restore-backup --yes a.com "$BAD";                                          as_changed a.com "a database copy that was cut off"
rebuild a.com 'f=$(ls *.sql.gz); { echo "CREATE TABLE half (i INT); nonsense;"; echo "-- Dump completed"; } | gzip > $f'
run restore-backup --yes a.com "$BAD";                                          as_changed a.com "an import that fails"
rebuild a.com 'rm *.sql.gz'; run restore-backup --yes a.com "$BAD";             as_changed a.com "a backup without a database"
echo junk > "$T/junk.tar.gz"; run restore-backup --yes a.com "$T/junk.tar.gz";  as_changed a.com "a damaged archive"
set_field a.com PROTECTED true; run restore-backup --yes a.com "$(archive a.com)"; as_changed a.com "a protected site"; set_field a.com PROTECTED false
touch "$T/broken/mariadb-dump"; run restore-backup --yes a.com "$(archive a.com)"; rm "$T/broken/mariadb-dump"; as_changed a.com "a database that cannot be saved first"
make_site c.com; set_field a.com DB_NAME c_com; run restore-backup --yes a.com "$(archive a.com)"; set_field a.com DB_NAME a_com
assert_eq "c.com;" "$(orders c.com)" "a record that names another site's database does not overwrite that"
as_changed a.com "a wrong record"

rebuild a.com 'sed -i.bak "s/^TABLE_PREFIX=.*/TABLE_PREFIX=\"old_\"/" a.com.conf; rm a.com.conf.bak'
run restore-backup --yes a.com "$BAD";                                          as_changed a.com "a backup of an earlier installation"
command_ cp <<<'case "$*" in *a.com/wp-config.php*) exit 1 ;; esac; exec /bin/cp "$@"'; run restore-backup --yes a.com "$(archive a.com)"; rm "$T/bin/cp"
as_changed a.com "a wp-config.php that cannot be kept"

# The step that moves the current files aside fails: they must not be deleted.
command_ mv <<<'case "$*" in *"$WWW_/a.com "*pre-restore*) exit 1 ;; esac; exec /bin/mv "$@"'; WWW_="$WWW" run restore-backup --yes a.com "$(archive a.com)"; rm "$T/bin/mv"
as_changed a.com "files that cannot be moved aside"
# The same for a site that has no record.
mv "$SITES/a.com.conf" "$T/"; command_ mv <<<'case "$*" in *"$WWW_/a.com "*pre-restore*) exit 1 ;; esac; exec /bin/mv "$@"'; WWW_="$WWW" run restore-backup --yes a.com "$(archive a.com)"; rm "$T/bin/mv"
assert_file_absent "$SITES/a.com.conf" "a record that was restored for nothing is taken away"; mv "$T/a.com.conf" "$SITES/"
as_changed a.com "files of a site without a record"

assert_eq "" "$(ls "$T/tmp")" "no copy of an archive is left in the temporary folder"

# --- an old dev site, after it went live ---
make_site dev.com TYPE=dev; run backup daily; old="$(archive dev.com)"; certificate live.com "live.com"
run promote-site dev.com live.com; assert_eq 0 "$RC" "(a dev site goes live)"; change live.com
for how in "" --files-only --database-only; do
    run restore-backup --yes $how dev.com "$old"
    assert_eq "1 dev.com;later;" "$RC $(orders live.com)" "its old backup does not touch the live site ${how:-(both)}"
    assert_file_absent "$SITES/dev.com.conf" "and leaves no record behind ${how:-(both)}"
    assert_file_absent "$WWW/dev.com" "nor files that use the live database ${how:-(both)}"
done

# --- a database user that somebody else has now ---
make_site e.com; run backup daily; run remove-site --force --database --files e.com
sql "CREATE USER 'u_e_com'@'localhost' IDENTIFIED BY 'theirs'"; run restore-backup --yes e.com "$(archive e.com)"
assert_eq 1 "$(mariadb --defaults-extra-file=<(printf '[client]\nuser=u_e_com\npassword=theirs\n') -N -e "SELECT 1")" "its password is not changed"
assert_contains "$OUT" "exists with another password" "and the reason is given"
