#!/usr/bin/env bash
# remove-site.sh: what goes, what stays, and when it refuses.
source "$(dirname "${BASH_SOURCE[0]}")/lib/server.sh"
start_database
exists() { sql "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$1'"; }
all=(--force --database --files)

make_site shop.com; make_site other.com; certificate shop.com "shop.com www.shop.com"; run backup daily
run remove-site shop.com --dry-run; assert_contains "$OUT" "shop_com" "--dry-run shows what belongs to the site"
assert_file_present "$WWW/shop.com" "and removes nothing"
run remove-site --force shop.com
assert_eq "0 1" "$RC $(exists shop_com)" "--force alone keeps the database"
assert_file_present "$WWW/shop.com/wp-config.php" "and the files"

make_site shop.com; run remove-site "${all[@]}" shop.com
assert_eq "0 0" "$RC $(exists shop_com)" "a site is removed with its database"
assert_file_absent "$WWW/shop.com" "its files"
assert_file_absent "$NGINX_AVAILABLE/shop.com.conf" "its nginx configuration"
assert_file_absent "$LETSENCRYPT_LIVE/shop.com" "its certificate"
assert_file_absent "$SITES/shop.com.conf" "its record"
assert_refuses "and its user" grep -qx wp-shop-com "$T/users"
assert_eq 0 "$(sql "SELECT COUNT(*) FROM mysql.user WHERE User='u_shop_com'")" "and database user"
assert_contains "$(gunzip -c "$BACKUPS"/shop.com/pre-removal/*.gz)" "shop.com" "the database was saved first"
assert_file_present "$(archive shop.com)" "the backups stay"
assert_eq "other.com;" "$(orders other.com)" "another site is untouched"

refused() {     # <label> [arguments] — nothing of ref.com may be gone
    run remove-site "${all[@]}" "${@:2}" ref.com
    assert_eq "1 1 active" "$RC $(exists ref_com) $(field ref.com STATUS)" "$1: refused"
    assert_file_present "$WWW/ref.com/wp-config.php" "$1: the files are still there"
}
make_site ref.com PROTECTED=true;                refused "a protected site";            set_field ref.com PROTECTED false
make_site staging.ref.com TYPE=staging PARENT=ref.com DOC_ROOT="$WWW/ref.com/staging"; refused "a site with a staging copy"
rm "$SITES/staging.ref.com.conf";                refused "a copy inside that has no record"; rm -r "$WWW/ref.com/staging"
make_site twin.com DB_NAME=ref_com;              refused "a database that two sites use"; rm "$SITES/twin.com.conf" && rm -r "$WWW/twin.com"
sed -i.bak "s/ref_com'/wrong'/" "$WWW/ref.com/wp-config.php"; refused "a wp-config.php that names another database"; mv "$WWW/ref.com/wp-config.php.bak" "$WWW/ref.com/wp-config.php"
make_site same.com DOC_ROOT="$WWW/ref.com";      refused "a folder that two sites use"; rm "$SITES/same.com.conf"; make_site x.com; cp "$WWW/x.com/wp-config.php" "$T/x"; sed "s/x_com/ref_com/g" "$T/x" > "$WWW/ref.com/wp-config.php"
touch "$T/broken/mariadb";                       run remove-site "${all[@]}" ref.com; rm "$T/broken/mariadb"
assert_eq "1 1" "$RC $(exists ref_com)" "a database that does not answer: refused"
touch "$T/broken/mariadb-dump";                  refused "a database that cannot be saved"; rm "$T/broken/mariadb-dump"
set_field ref.com DB_HOST db.elsewhere.net; sed -i.bak "2i\\
define( 'DB_HOST', 'db.elsewhere.net' );
" "$WWW/ref.com/wp-config.php";                  refused "a database on another server"

# The database stops answering between two questions: this once deleted it without a copy.
make_site hic.com; mv "$T/bin/mariadb" "$T/bin/mariadb.real"
printf '#!/bin/bash\ncase "$*" in *SCHEMATA*) exit 1 ;; esac\nexec "$T/bin/mariadb.real" "$@"\n' > "$T/bin/mariadb"; chmod +x "$T/bin/mariadb"
run remove-site "${all[@]}" hic.com; mv "$T/bin/mariadb.real" "$T/bin/mariadb"
assert_eq "1 1" "$RC $(exists hic_com)" "a database that stumbles is not deleted"

# --- what another site needs stays ---
make_site one.com DB_USER=both; make_site two.com DB_USER=both; certificate one.com "one.com *.one.com"
run remove-site "${all[@]}" one.com
assert_eq "0 1" "$RC $(sql "SELECT COUNT(*) FROM mysql.user WHERE User='both'")" "a database user that another site needs stays"
assert_file_present "$LETSENCRYPT_LIVE/one.com" "and a certificate that covers more names"

# --- a staging copy, inside its site ---
make_site par.com; make_site staging.par.com TYPE=staging PARENT=par.com DOC_ROOT="$WWW/par.com/staging" SITE_USER=wp-par-com
run remove-site "${all[@]}" staging.par.com
assert_file_absent "$WWW/par.com/staging" "a staging copy is removed"
assert_eq "0 par.com;" "$RC $(orders par.com)" "and its site is untouched"
assert_allows "the user they share stays" grep -qx wp-par-com "$T/users"
