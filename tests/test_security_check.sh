#!/usr/bin/env bash
# security-check.sh deterministic scanner tests — no network and no WP-CLI.

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$ROOT/tests/lib/assert.sh"

TMP="$(mktemp -d)" || exit 1
_cleanup() { rm -rf "${TMP:?}"; }

HELPER="$ROOT/apps/lib/security-scan.php"
FEED="$ROOT/tests/fixtures/security/wordfence-v3.json"
CORE_FEED="$ROOT/tests/fixtures/security/wordfence-core-advisory.json"
NO_PATCH_FEED="$ROOT/tests/fixtures/security/wordfence-plugin-no-patch.json"
MULTI_FIX_FEED="$ROOT/tests/fixtures/security/wordfence-multiple-fixes.json"
URGENCY_FEED="$ROOT/tests/fixtures/security/wordfence-urgency-headline.json"
SITE="$TMP/www/example.test"
PLUGIN="$SITE/wp-content/plugins/fixture-vulnerable/fixture-vulnerable.php"

mkdir -p "$SITE/wp-includes" \
    "$SITE/wp-content/plugins/fixture-vulnerable" \
    "$SITE/wp-content/themes" \
    "$SITE/wp-content/uploads" \
    "$TMP/apps/sites.d" "$TMP/cache/security/checksums" "$TMP/logs/reports"

printf '%s\n' \
    '<?php' \
    "\$wp_version = '6.8.2';" \
    "\$wp_local_package = 'en_US';" \
    > "$SITE/wp-includes/version.php"

write_plugin() {
    printf '%s\n' \
        '<?php' \
        '/*' \
        'Plugin Name: Fixture Vulnerable Plugin' \
        "Version: $1" \
        '*/' \
        '$stored_signature = "eval(base64_decode("; // Scanner rule data, not execution.' \
        > "$PLUGIN"
}

write_safe_config() {
    printf '%s\n' \
        '<?php' \
        "define('DB_NAME', 'fixture');" \
        "define('DB_USER', 'fixture_user');" \
        "define('DB_PASSWORD', 'fixture-database-password-with-high-entropy');" \
        "define('AUTH_KEY',         'fixture-auth-key-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');" \
        "define('SECURE_AUTH_KEY',  'fixture-secure-auth-key-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb');" \
        "define('LOGGED_IN_KEY',    'fixture-logged-in-key-ccccccccccccccccccccccccccccccccccc');" \
        "define('NONCE_KEY',        'fixture-nonce-key-dddddddddddddddddddddddddddddddddddd');" \
        "define('AUTH_SALT',        'fixture-auth-salt-eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee');" \
        "define('SECURE_AUTH_SALT', 'fixture-secure-auth-salt-fffffffffffffffffffffffffffffff');" \
        "define('LOGGED_IN_SALT',   'fixture-logged-in-salt-ggggggggggggggggggggggggggggggg');" \
        "define('NONCE_SALT',       'fixture-nonce-salt-hhhhhhhhhhhhhhhhhhhhhhhhhhhhhhhhhh');" \
        "define('ALLOW_UNFILTERED_UPLOADS', false);" \
        "define('WP_ALLOW_REPAIR', false);" \
        "define('WP_DEBUG', false);" \
        "define('WP_DEBUG_DISPLAY', false);" \
        "define('DISALLOW_FILE_EDIT', true);" \
        > "$SITE/wp-config.php"
    chmod 640 "$SITE/wp-config.php"
}

write_safe_config
write_plugin "1.2.1"
printf '%s\n' \
    '<?php' \
    '$body = base64_decode($_POST["chunk"]);' \
    '$data = decrypt_backup_chunk($body);' \
    > "$SITE/wp-content/plugins/fixture-vulnerable/legitimate-transfer.php"

assert_allows "valid Wordfence fixture accepted" \
    php "$HELPER" validate-feed "$FEED"
assert_allows "streaming Wordfence parser accepts keyed feed" \
    env SECURITY_FEED_STREAM_THRESHOLD_BYTES=1 php "$HELPER" validate-feed "$FEED"
assert_refuses "malformed feed rejected" \
    php "$HELPER" validate-feed "$ROOT/ReadMe.md"

printf 'example.test\t%s\n' "$SITE" > "$TMP/sites.tsv"
filtered="$(SECURITY_FEED_STREAM_THRESHOLD_BYTES=1 php "$HELPER" filter-feed "$FEED" "$TMP/sites.tsv")"
assert_contains "$filtered" '"relevant_records": 2' "streaming filter keeps installed components"

safe="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$safe" '"verdict": "NO_INDICATORS"' "patched plugin is not exposed"
assert_not_contains "$safe" 'request-base64-execution' "request decoding is not execution evidence"

core_advisory="$(php "$HELPER" scan-site example.test "$SITE" "$CORE_FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$core_advisory" '"verdict": "ADVISORY"' "unpatched wildcard core issue is advisory-only"
assert_contains "$core_advisory" '"actionability": "monitor_unpatched_core"' "core advisory does not prescribe update"
assert_contains "$core_advisory" '"actionable_components": 0' "core advisory does not inflate actionable count"

write_plugin "4.0.0"
no_patch="$(php "$HELPER" scan-site example.test "$SITE" "$NO_PATCH_FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$no_patch" '"verdict": "EXPOSED"' "bounded plugin issue stays actionable without patch"
assert_contains "$no_patch" '"patch_status": "not_reported_by_wordfence"' "empty fix remains feed-qualified"

write_plugin "2.0.0.1"
multi_fix="$(php "$HELPER" scan-site example.test "$SITE" "$MULTI_FIX_FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$multi_fix" '"lowest_feed_reported_clear_version": "2.0.0.7"' "combined fix clears every matched advisory"
assert_contains "$multi_fix" '"2.0.0.5"' "individual earlier fix remains visible"

mkdir "$TMP/urgency-sites"
php "$HELPER" scan-site example.test "$SITE" "$URGENCY_FEED" quick \
    "$TMP/cache/security/checksums" > "$TMP/urgency-sites/example.test.json"
urgency_report="$(php "$HELPER" report quick cached "$TMP/urgency-sites")"
assert_contains "$urgency_report" 'Unauthenticated privilege escalation trigger' \
    "immediate action headline names the advisory that triggered urgency"
assert_contains "$urgency_report" '"triggering_advisories": [' \
    "report records urgency-triggering advisories"

write_plugin "6.9.0"
exact_safe="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$exact_safe" '"verdict": "NO_INDICATORS"' "version below exact affected version is not exposed"
assert_not_contains "$exact_safe" 'CVE-2099-0002' "unaffected exact-version CVE is omitted"

write_plugin "6.9.1"
exact_affected="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$exact_affected" '"verdict": "EXPOSED"' "exact affected version is exposed"
assert_contains "$exact_affected" '"from_version": "6.9.1"' "report retains exact affected range"
assert_contains "$exact_affected" '"patch_available": true' "report identifies available patch"

write_plugin "1.2.1"
requests="$(php "$HELPER" checksum-requests "$SITE")"
core_cache="$(printf '%s\n' "$requests" | awk -F '	' '$1 == "core" { print $2; exit }')"
plugin_cache="$(printf '%s\n' "$requests" | awk -F '	' '$1 == "plugin" { print $2; exit }')"
core_md5="$(php -r 'echo md5_file($argv[1]);' "$SITE/wp-includes/version.php")"
plugin_md5="$(php -r 'echo md5_file($argv[1]);' "$PLUGIN")"
transfer_md5="$(php -r 'echo md5_file($argv[1]);' \
    "$SITE/wp-content/plugins/fixture-vulnerable/legitimate-transfer.php")"
printf '{"checksums":{"wp-includes/version.php":"%s","wp-content/themes/twentytwentyfive/style.css":"missing","license.txt":"missing","readme.html":"missing"}}\n' "$core_md5" \
    > "$TMP/cache/security/checksums/$core_cache"
printf '{"files":{"fixture-vulnerable.php":{"md5":["%s"]},"legitimate-transfer.php":{"md5":["%s"]},"readme.txt":{"md5":["missing"]}}}\n' \
    "$plugin_md5" "$transfer_md5" \
    > "$TMP/cache/security/checksums/$plugin_cache"

full_safe="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" full "$TMP/cache/security/checksums")"
assert_contains "$full_safe" '"verdict": "NO_INDICATORS"' "matching official checksums pass"

# An amended release keeps the original hash and adds the amended one. Either
# accepted hash must pass, and sha256 must win over a stale md5 entry.
plugin_sha="$(php -r 'echo hash_file("sha256", $argv[1]);' "$PLUGIN")"
decoy_sha="$(php -r 'echo hash("sha256", "decoy");')"
saved_plugin_cache="$(cat "$TMP/cache/security/checksums/$plugin_cache")"
printf '{"files":{"fixture-vulnerable.php":{"sha256":["%s","%s"],"md5":["decoy"]},"legitimate-transfer.php":{"md5":["%s"]},"readme.txt":{"md5":["missing"]}}}\n' \
    "$decoy_sha" "$plugin_sha" "$transfer_md5" \
    > "$TMP/cache/security/checksums/$plugin_cache"
amended="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" full "$TMP/cache/security/checksums")"
assert_contains "$amended" '"verdict": "NO_INDICATORS"' "amended release matches a later accepted hash"
assert_not_contains "$amended" 'checksum-mismatch' "amended release is not reported as modified"
printf '%s\n' "$saved_plugin_cache" > "$TMP/cache/security/checksums/$plugin_cache"

# A manifest dotfile must match the dotfile on disk. ltrim()'s character mask
# strips the leading dot, which would report the dotfile as unexpected code.
printf '%s\n' 'module.exports = {};' \
    > "$SITE/wp-content/plugins/fixture-vulnerable/.prettierrc.js"
dotfile_md5="$(php -r 'echo md5_file($argv[1]);' \
    "$SITE/wp-content/plugins/fixture-vulnerable/.prettierrc.js")"
printf '{"files":{"fixture-vulnerable.php":{"md5":["%s"]},"legitimate-transfer.php":{"md5":["%s"]},".prettierrc.js":{"md5":["%s"]},"readme.txt":{"md5":["missing"]}}}\n' \
    "$plugin_md5" "$transfer_md5" "$dotfile_md5" \
    > "$TMP/cache/security/checksums/$plugin_cache"
dotfile_safe="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" full "$TMP/cache/security/checksums")"
assert_contains "$dotfile_safe" '"verdict": "NO_INDICATORS"' "manifest dotfile matches dotfile on disk"
assert_not_contains "$dotfile_safe" 'checksum-unexpected' "manifest dotfile is not reported as unexpected"
printf '%s\n' "$saved_plugin_cache" > "$TMP/cache/security/checksums/$plugin_cache"
rm -f "$SITE/wp-content/plugins/fixture-vulnerable/.prettierrc.js"

printf '%s\n' '// unexpected modification' >> "$PLUGIN"
full_changed="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" full "$TMP/cache/security/checksums")"
assert_contains "$full_changed" '"verdict": "SUSPICIOUS"' "plugin checksum drift is suspicious"
assert_contains "$full_changed" 'checksum-mismatch' "checksum drift identifies modified file"
write_plugin "1.2.1"

printf '%s\n' '<?php function unexpected_fixture_file() {}' \
    > "$SITE/wp-content/plugins/fixture-vulnerable/unexpected.php"
full_unexpected="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" full "$TMP/cache/security/checksums")"
assert_contains "$full_unexpected" '"verdict": "SUSPICIOUS"' "unexpected executable plugin file is suspicious"
assert_contains "$full_unexpected" 'checksum-unexpected' "official manifest detects unexpected executable plugin file"
rm -f "$SITE/wp-content/plugins/fixture-vulnerable/unexpected.php"

write_plugin "1.2.0"
exposed="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$exposed" '"verdict": "EXPOSED"' "affected boundary version is exposed"
assert_contains "$exposed" 'CVE-2099-0001' "CVE retained in finding"
assert_contains "$exposed" '"patched_versions": [' "patched versions retained"
assert_contains "$exposed" '"affected_components": 1' "advisories grouped by affected component"
assert_contains "$exposed" '"lowest_feed_reported_clear_version": "1.2.1"' "lowest clearing version derived from feed"

# Dev, staging and blueprint sites are reported like any other, because a hacked test
# site is a way onto the server. SECURITY_QUIET_NONLIVE=yes limits them to signs of a
# break-in; an unknown type is never silenced.
loud="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums" dev)"
assert_contains "$loud" '"verdict": "EXPOSED"' "a vulnerable dev site is reported by default"
typo="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums" prodution quiet-nonlive)"
assert_contains "$typo" '"verdict": "EXPOSED"' "a misspelled type is not silenced"
dev_exposed="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums" dev quiet-nonlive)"
assert_contains "$dev_exposed" '"live": false' "non-live site is marked not live"
assert_contains "$dev_exposed" '"verdict": "NO_INDICATORS"' "non-live vulnerability alone does not change verdict"
mkdir "$TMP/nonlive-sites"
printf '%s\n' "$dev_exposed" > "$TMP/nonlive-sites/example.test.json"
nonlive_report="$(php "$HELPER" report quick cached "$TMP/nonlive-sites")"
assert_contains "$nonlive_report" '"verdict": "NO_INDICATORS"' "non-live vulnerability does not affect overall verdict"
assert_contains "$nonlive_report" '"immediate_actions": []' "non-live vulnerability creates no immediate action"
assert_contains "$nonlive_report" '"prompt_actions": []' "non-live vulnerability creates no prompt action"
rm -r "$TMP/nonlive-sites"
printf '%s\n' "<?php eval(base64_decode('ZWNobyAxOw=='));" \
    > "$SITE/wp-content/plugins/fixture-vulnerable/backdoor.php"
dev_compromised="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums" dev quiet-nonlive)"
assert_contains "$dev_compromised" '"verdict": "LIKELY_COMPROMISED"' "non-live site still reports compromise evidence"
rm -f "$SITE/wp-content/plugins/fixture-vulnerable/backdoor.php"

printf '%s\n' '<?php echo "custom upload handler";' \
    > "$SITE/wp-content/uploads/custom-handler.php"
uploads="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$uploads" '"verdict": "EXPOSED"' "low-confidence uploads do not override exposure"
assert_not_contains "$uploads" '"verdict": "LIKELY_COMPROMISED"' "uploads backup code is not execution evidence"
assert_contains "$uploads" 'php-in-uploads' "PHP in uploads is aggregated"

rm -f "$SITE/wp-content/uploads/custom-handler.php"
mkdir -p "$SITE/wp-content/uploads/arbitrary-storage/backup"
printf '%s\n' "<?php eval(base64_decode('ZWNobyAxOw=='));" \
    > "$SITE/wp-content/uploads/arbitrary-storage/backup/site.php"
stored_upload="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_not_contains "$stored_upload" '"verdict": "LIKELY_COMPROMISED"' "stored upload code is not execution evidence"
assert_contains "$stored_upload" 'php-in-uploads' "upload storage uses a generic path rule"
rm -r "$SITE/wp-content/uploads/arbitrary-storage"

chmod 777 "$SITE/wp-content/plugins/fixture-vulnerable"
permissions="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$permissions" '"verdict": "SUSPICIOUS"' "world-writable code directory is suspicious"
assert_contains "$permissions" '"actionability": "immediate"' "world-writable code requires immediate action"
chmod 755 "$SITE/wp-content/plugins/fixture-vulnerable"

chmod 644 "$SITE/wp-config.php"
config_permissions="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$config_permissions" 'other-readable-wp-config' "world-readable wp-config is reported"
write_safe_config

printf '%s\n' \
    '<?php' \
    "define('DB_USER', 'root');" \
    "define('DB_PASSWORD', '');" \
    "define('AUTH_KEY', 'put your unique phrase here');" \
    "define('SECURE_AUTH_KEY', 'duplicate-secret-value-that-is-long-enough-123456789');" \
    "define('LOGGED_IN_KEY', 'duplicate-secret-value-that-is-long-enough-123456789');" \
    "define('NONCE_KEY', 'short');" \
    "define('AUTH_SALT', getenv('AUTH_SALT'));" \
    "define('ALLOW_UNFILTERED_UPLOADS', 1);" \
    "define('WP_ALLOW_REPAIR', true);" \
    "define('WP_DEBUG', true);" \
    "define('WP_DEBUG_DISPLAY', true);" \
    "define('WP_DEBUG_LOG', true);" \
    > "$SITE/wp-config.php"
chmod 640 "$SITE/wp-config.php"
unsafe_config="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$unsafe_config" 'weak-wordpress-auth-secrets' "weak authentication secrets are reported"
assert_contains "$unsafe_config" 'dynamic-wordpress-auth-secrets' "dynamic authentication secrets are not assessed"
assert_contains "$unsafe_config" 'empty-database-password' "empty database password is reported"
assert_contains "$unsafe_config" 'privileged-database-account' "privileged database account is reported"
assert_contains "$unsafe_config" 'unfiltered-uploads-enabled' "unfiltered uploads are reported"
assert_contains "$unsafe_config" 'wordpress-debug-enabled' "production debug mode is reported"
assert_not_contains "$unsafe_config" 'duplicate-secret-value' "secret values never leak into reports"
assert_not_contains "$unsafe_config" 'put your unique phrase here' "placeholder secret never leaks into reports"
write_safe_config

printf '%s\n' '<?php // exposed config backup' > "$SITE/wp-config.php.bak"
printf '%s\n' '-- exposed database backup' > "$SITE/example.sql.gz"
artifacts="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$artifacts" '"actionability": "immediate"' "public sensitive artifacts are immediate"
assert_contains "$artifacts" 'wp-config.php.bak' "public wp-config backup path is reported"
assert_contains "$artifacts" 'example.sql.gz' "public SQL dump path is reported"
rm -f "$SITE/wp-config.php.bak" "$SITE/example.sql.gz"

# The scanner stays generic: every wp-content path it names is a standard
# WordPress or PHP location, never the folder of one plugin, theme or vendor.
standard_paths=" wp-content/ wp-content/plugins wp-content/themes wp-content/uploads
 wp-content/cache wp-content/upgrade wp-content/backup wp-content/backups
 wp-content/debug.log wp-content/error_log wp-content/php_errors.log "
specific_paths=""
while IFS= read -r known_path; do
    [ "$known_path" = "wp-content/" ] || known_path="${known_path%/}"
    case "$(printf '%s' "$standard_paths" | tr '\n' ' ')" in
        *" $known_path "*) ;;
        *) specific_paths="${specific_paths}${known_path} " ;;
    esac
done < <(grep -oE 'wp-content/[A-Za-z0-9_./-]*' "$HELPER" | sort -u)
assert_eq "" "$specific_paths" "scanner hard-codes no plugin- or theme-specific path"
# The check above sees whole paths only. An exception can also be written as a
# bare name, so look for the most widely installed plugins and themes as well.
source_text="$(cat "$HELPER")"
for vendor_rule in elementor woocommerce jetpack akismet yoast rank-math updraft litespeed sucuri ithemes wp-rocket divi astra; do
    assert_not_contains "$source_text" "$vendor_rule" \
        "scanner has no exception for ${vendor_rule}"
done

mkdir "$SITE/wp-content/runtime-data"
printf '%s\n' '<?php // active-path coverage fixture' \
    > "$SITE/wp-content/runtime-data/config.php"
chmod 000 "$SITE/wp-content/runtime-data"
if [ "$(id -u)" -ne 0 ]; then
    incomplete="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
    assert_contains "$incomplete" '"scan_complete": false' \
        "unreadable non-upload path remains an honest coverage gap"
    assert_contains "$incomplete" 'unreadable_directory' \
        "generic scanner does not suppress unknown runtime paths"
fi
chmod 700 "$SITE/wp-content/runtime-data"
rm -r "$SITE/wp-content/runtime-data"

printf '%s\n' "<?php eval(base64_decode('ZWNobyAxOw=='));" \
    > "$SITE/wp-content/plugins/fixture-vulnerable/backdoor.php"
compromised="$(php "$HELPER" scan-site example.test "$SITE" "$FEED" quick "$TMP/cache/security/checksums")"
assert_contains "$compromised" '"verdict": "LIKELY_COMPROMISED"' "active executable pattern raises likely compromised"
assert_contains "$compromised" 'eval-base64' "high-risk execution pattern is reported"

requests="$(php "$HELPER" checksum-requests "$SITE")"
assert_contains "$requests" "api.wordpress.org/core/checksums" "core checksum endpoint generated directly"
assert_contains "$requests" "downloads.wordpress.org/plugin-checksums" "plugin checksum endpoint generated directly"
assert_not_contains "$requests" "wp-cli" "checksum requests do not use WP-CLI"

printf '%s\n' \
    'TYPE="production"' \
    'STATUS="active"' \
    'DB_NAME="example_db"' \
    'DB_USER="example_user"' \
    'TABLE_PREFIX="wp_"' \
    "DOC_ROOT=\"$SITE\"" \
    'BACKUP_FREQ="none"' \
    > "$TMP/apps/sites.d/example.test.conf"

run_scanner() {
    APP_HOME="$TMP" \
    APP_DIR="$TMP/apps" \
    SITES_DIR="$TMP/apps/sites.d" \
    SERVER_CONF="$TMP/apps/server.conf" \
    CACHE_ROOT="$TMP/cache" \
    LOGS_ROOT="$TMP/logs" \
    SECURITY_CACHE_DIR="$TMP/cache/security" \
    SECURITY_CHECKSUM_CACHE="$TMP/cache/security/checksums" \
    SECURITY_FEED_CACHE="$FEED" \
    SECURITY_FEED_MAX_AGE_HOURS=999999 \
    SECURITY_REPORT_DIR="$TMP/logs/reports" \
    SECURITY_LOG_FILE="$TMP/logs/security-check.log" \
    SECURITY_STATE_FILE="$TMP/logs/security-webhook.state" \
    SECURITY_LOCK_FILE="$TMP/security.lock" \
    bash "$ROOT/apps/security-check.sh" --offline --quick --quiet
}

scanner_out="$(run_scanner 2>&1)"
scanner_rc=$?
assert_eq "1" "$scanner_rc" "scanner exits 1 when findings need attention"
assert_contains "$scanner_out" "LIKELY_COMPROMISED" "quiet scanner prints actionable summary"
assert_contains "$scanner_out" "IMMEDIATE ACTIONS" "quiet scanner prints urgent actions"
assert_contains "$scanner_out" "Fixed in: 1.2.1" "quiet scanner prints feed-reported fix"
assert_file_present "$TMP/logs/reports/latest.json" "latest JSON report written"
assert_grep '"verdict": "LIKELY_COMPROMISED"' "$TMP/logs/reports/latest.json" "report has overall verdict"
assert_grep '"version": 5' "$TMP/logs/reports/latest.json" "report identifies revised scanner"
assert_grep '"fetched_at":' "$TMP/logs/reports/latest.json" "report includes feed freshness"
assert_grep '"immediate_actions": \[' "$TMP/logs/reports/latest.json" "webhook report carries immediate actions"
assert_grep 'Security scan:' "$TMP/logs/security-check.log" "human log appended"

rm -f "$SITE/wp-content/plugins/fixture-vulnerable/backdoor.php"
write_plugin "1.2.1"
scanner_out="$(run_scanner 2>&1)"
scanner_rc=$?
assert_eq "0" "$scanner_rc" "scanner exits 0 when complete with no indicators"
assert_contains "$scanner_out" "NO_INDICATORS" "healthy result uses conservative verdict"

write_plugin "1.2.0"
perl -pi -e 's/^TYPE="production"/TYPE="dev"/' "$TMP/apps/sites.d/example.test.conf"
run_scanner >/dev/null 2>&1; assert_ne "0" "$?" "a vulnerable dev site raises an alarm by default"
dev_scanner_out="$(SECURITY_QUIET_NONLIVE=yes run_scanner 2>&1)"
dev_scanner_rc=$?
assert_eq "0" "$dev_scanner_rc" "SECURITY_QUIET_NONLIVE=yes ignores vulnerability findings on dev sites"
assert_contains "$dev_scanner_out" "NO_INDICATORS" "dev site reports no indicators"
perl -pi -e 's/^TYPE="dev"/TYPE="production"/' "$TMP/apps/sites.d/example.test.conf"
write_plugin "1.2.1"
