<?php
/**
 * srdb.php — replace a domain in a whole WordPress database
 *
 * WordPress and its plugins store settings as serialized PHP, where every text has its
 * length in front (s:19:"https://example.com"). This corrects each length, also in objects
 * of plugins that are not loaded. All changes are saved together or not at all.
 *
 * Usage: SRDB_DB= SRDB_USER= SRDB_PASS= [SRDB_SOCKET=] php srdb.php <table prefix> <old> <new>
 */

if ($argc < 4) { fwrite(STDERR, "usage: srdb.php <prefix> <old> <new>\n"); exit(2); }
list(, $prefix, $old, $new) = $argv;

mysqli_report(MYSQLI_REPORT_OFF);
$m = new mysqli('localhost', getenv('SRDB_USER'), getenv('SRDB_PASS'), getenv('SRDB_DB'), 0, getenv('SRDB_SOCKET') ?: null);
if ($m->connect_errno) { fwrite(STDERR, "connect failed: {$m->connect_error}\n"); exit(1); }

// Change the domain where it stands on its own, also behind "www." and in an encoded address
// (%2F%2Fexample.com), but not inside a longer name: a change of brand.co must leave
// brand.com and shop.brand.co alone.
function rep($text, $old, $new) {
    return preg_replace('/(?:(?<![A-Za-z0-9.-])|(?<=www\.)|(?<=%2F))' . preg_quote($old, '/') . '(?![A-Za-z0-9-]|\.[A-Za-z0-9])/', $new, $text) ?? $text;
}

/** Replace within one value, preserving serialization if it is serialized. */
function fix($val, $old, $new) {
    // Plugins store objects of their own classes. Without those classes PHP cannot
    // rebuild them, so change the text itself and correct each length in front of it.
    if (preg_match('/^(?:a|O|C|s):\d+:/', $val) && @unserialize($val, ['allowed_classes' => false]) !== false) {
        $new_val = fix_serialized($val, $old, $new);
        // Some classes write their own format with lengths we cannot correct: leave those.
        return @unserialize($new_val, ['allowed_classes' => false]) !== false ? $new_val : $val;
    }
    return rep($val, $old, $new);
}

/** Walk a serialized value from string to string (s:LENGTH:"..."), keep all else. */
function fix_serialized($s, $old, $new) {
    $out = ''; $i = 0; $n = strlen($s);
    while ($i < $n) {
        if ($s[$i] === 's' && preg_match('/\Gs:(\d+):"/', $s, $m, 0, $i)) {
            $start = $i + strlen($m[0]); $text = substr($s, $start, (int) $m[1]);
            $text = fix($text, $old, $new);
            $out .= 's:' . strlen($text) . ':"' . $text . '";';
            $i = $start + (int) $m[1] + 2;
            continue;
        }
        $out .= $s[$i++];
    }
    return $out;
}

// Every text column of every table with the site's prefix, so data of any plugin is
// covered. Users, sessions and post GUIDs (identifiers, not addresses) stay as they are.
$targets = [];
$like = $m->real_escape_string(addcslashes($prefix, '_%\\')) . '%';
$res = $m->query("SELECT c.TABLE_NAME t, c.COLUMN_NAME c, (SELECT GROUP_CONCAT(k.COLUMN_NAME ORDER BY k.ORDINAL_POSITION) FROM information_schema.KEY_COLUMN_USAGE k
    WHERE k.TABLE_SCHEMA = c.TABLE_SCHEMA AND k.TABLE_NAME = c.TABLE_NAME AND k.CONSTRAINT_NAME = 'PRIMARY') pk
    FROM information_schema.COLUMNS c JOIN information_schema.TABLES b ON b.TABLE_SCHEMA = c.TABLE_SCHEMA AND b.TABLE_NAME = c.TABLE_NAME AND b.TABLE_TYPE = 'BASE TABLE'
    WHERE c.TABLE_SCHEMA = DATABASE() AND c.TABLE_NAME LIKE '$like' AND c.DATA_TYPE IN ('char','varchar','tinytext','text','mediumtext','longtext','json')");
if (!$res) { fwrite(STDERR, "cannot list the tables: {$m->error}\n"); exit(1); }
while ($r = $res->fetch_assoc()) {
    if ($r['pk'] === null || strpos($r['pk'], ',') !== false) continue;     // needs one key column to update by
    if ($r['c'] === $r['pk'] || $r['t'] === "{$prefix}users" || ($r['t'] === "{$prefix}posts" && $r['c'] === 'guid')) continue;
    $targets[] = [$r['t'], $r['pk'], $r['c']];
}

$changed = 0;
$esc = $m->real_escape_string(addcslashes($old, '_%\\'));
if (!$m->query('START TRANSACTION')) { fwrite(STDERR, "cannot start: {$m->error}\n"); exit(1); }
foreach ($targets as list($table, $pk, $col)) {
    $res = @$m->query("SELECT `$pk`, `$col` FROM `$table` WHERE `$col` LIKE '%{$esc}%'");
    if (!$res) { fwrite(STDERR, "cannot read $table: {$m->error}\n"); $m->query('ROLLBACK'); exit(1); }
    while ($row = $res->fetch_assoc()) {
        $nv = fix($row[$col], $old, $new);
        if ($nv !== $row[$col]) {
            $st = $m->prepare("UPDATE `$table` SET `$col` = ? WHERE `$pk` = ?");
            if (!$st || !$st->bind_param("ss", $nv, $row[$pk]) || !$st->execute()) {
                fwrite(STDERR, "cannot update $table: {$m->error}\n"); $m->query('ROLLBACK'); exit(1);
            }
            $changed++;
        }
    }
}
if (!$m->query("COMMIT")) { fwrite(STDERR, "cannot save: {$m->error}\n"); exit(1); }
echo "replaced in {$changed} row(s)\n";
