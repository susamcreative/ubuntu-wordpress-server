#!/usr/bin/env bash
#
# rebind.sh — wp-config.php, and giving a copied WordPress its own address and users
#

# A complete wp-config.php. Copies never keep the original's file, so there is no moment in
# which a copy uses the database of its original.
write_wpconfig() (  # <folder> <db> <db user> <db password> <table prefix> <site user> [object cache password]
    umask 077
    {
        printf "<?php\ndefine( 'DB_NAME', '%s' );\ndefine( 'DB_USER', '%s' );\ndefine( 'DB_PASSWORD', '%s' );\n" "$2" "$3" "$4"
        printf "define( 'DB_HOST', 'localhost' );\ndefine( 'DB_CHARSET', 'utf8mb4' );\ndefine( 'DB_COLLATE', '' );\n\n"
        for k in AUTH_KEY SECURE_AUTH_KEY LOGGED_IN_KEY NONCE_KEY AUTH_SALT SECURE_AUTH_SALT LOGGED_IN_SALT NONCE_SALT; do
            printf "define( '%s', '%s' );\n" "$k" "$(random_text 64)"
        done
        printf "\n\$table_prefix = '%s';\n\ndefine( 'WP_CACHE_KEY_SALT', '%s' );\n" "$5" "$(random_text 16)"
        [ -z "${7:-}" ] || cache_settings "$6" "$7"
        printf "define( 'DISABLE_WP_CRON', true );\ndefine( 'FS_METHOD', 'direct' );\ndefine( 'WP_DEBUG', false );\n\n"
        printf "if ( ! defined( 'ABSPATH' ) ) {\n    define( 'ABSPATH', __DIR__ . '/' );\n}\nrequire_once ABSPATH . 'wp-settings.php';\n"
    } > "$1/wp-config.php"
)
cache_settings() {  # <site user> <password>
    printf "define( 'WP_REDIS_PREFIX', '%s:' );\ndefine( 'WP_REDIS_USERNAME', '%s' );\ndefine( 'WP_REDIS_PASSWORD', '%s' );\ndefine( 'WP_REDIS_SELECTIVE_FLUSH', true );\n" "$1" "$1" "$2"
}

# Change one value in wp-config.php, or add it right below "<?php": WordPress starts at the
# end of the file, so anything added there would come too late.
set_wpconfig_value() {  # <folder> <user> <CONSTANT> <value>
    local f="$1/wp-config.php" text; text="$(as_user "$2" cat "$f")" || return 1
    if grep -qE "define\([[:space:]]*['\"]$3['\"]" <<<"$text"; then
        text="$(sed -E "s@define\([[:space:]]*['\"]$3['\"][[:space:]]*,[[:space:]]*('[^']*'|\"[^\"]*\"|[^)]*)[[:space:]]*\)@define( '$3', '$4' )@" <<<"$text")"
    else
        local top="<?php"$'\n'"define( '$3', '$4' );"       # a variable, because bash versions treat quotes in ${.../...} differently
        text="${text/<\?php/$top}"
    fi
    printf '%s\n' "$text" | as_user "$2" tee "$f" >/dev/null
}

# After a restore: a new login to the object cache, because the old one was deleted together
# with the site.
connect_object_cache() {    # <folder> <site user>
    local pass; pass="$(setup_cache_login "$2")" || return 1
    [ -z "$pass" ] || { set_wpconfig_value "$1" "$2" WP_REDIS_PREFIX "$2:" && set_wpconfig_value "$1" "$2" WP_REDIS_USERNAME "$2" && set_wpconfig_value "$1" "$2" WP_REDIS_PASSWORD "$pass"; }
}

# Replace the old domain by the new one in the whole database (srdb.php).
rebind_urls() {     # <folder> <old domain> <new domain>
    read_wpconfig "$1/wp-config.php" || return 1
    SRDB_DB="$WPC_DB_NAME" SRDB_USER="$WPC_DB_USER" SRDB_PASS="$WPC_DB_PASSWORD" php "${_LIB_DIR}/srdb.php" "$WPC_TABLE_PREFIX" "$2" "$3"
}

# WordPress's own setting for search engines: 1 visible, 0 hidden.
set_indexing() {    # <db> <table prefix> <1|0>
    mysql_root "$1" -e "UPDATE \`${2}options\` SET option_value='$3' WHERE option_name='blog_public'"
}

# Replace all users by one new admin. WordPress accepts the MD5 value once and stores a
# strong hash at the first login.
scrub_users() {     # <db> <table prefix> <id> <login> <password> <email>
    local hash; hash="$(printf '%s' "$5" | php -r 'echo md5(stream_get_contents(STDIN));')"     # not as an argument, which every user can see
    mysql_root "$1" <<SQL
DELETE FROM \`${2}usermeta\`;
DELETE FROM \`${2}users\`;
INSERT INTO \`${2}users\` (ID, user_login, user_pass, user_nicename, user_email, user_registered, user_status, display_name)
  VALUES ($3, '$4', '$hash', 'admin', '$6', NOW(), 0, 'Admin');
INSERT INTO \`${2}usermeta\` (user_id, meta_key, meta_value)
  VALUES ($3, '${2}capabilities', 'a:1:{s:13:"administrator";s:1:"1";}'), ($3, '${2}user_level', '10');
SQL
}

# Files that page builders and cache plugins made for the old address. They make them again
# when a page is opened. Add a folder only if everything in it is made that way.
clear_generated_files() {   # <folder> <user>
    as_user "$2" rm -rf "${1:?}/wp-content/cache" "${1:?}/wp-content/uploads/elementor/css"
}
