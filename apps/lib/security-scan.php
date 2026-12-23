<?php
/**
 * security-scan.php — data-plane helper for security-check.sh.
 *
 * It never loads WordPress or executes site PHP. It only reads file headers,
 * JSON intelligence/checksum data, and file contents.
 */

declare(strict_types=1);

function fail(string $message, int $code = 2): never
{
    fwrite(STDERR, "ERROR: {$message}\n");
    exit($code);
}

function readJson(string $path): array
{
    if (!is_file($path) || !is_readable($path)) {
        fail("Unreadable JSON file: {$path}");
    }

    $decoded = json_decode((string) file_get_contents($path), true);
    if (!is_array($decoded)) {
        fail("Invalid JSON file: {$path}");
    }

    return $decoded;
}

function writeJson(mixed $value): void
{
    $json = json_encode(
        $value,
        JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE
    );
    if ($json === false) {
        fail('Could not encode JSON output');
    }
    echo $json, "\n";
}

/**
 * Accept Wordfence's keyed feed plus common API envelope variants so provider
 * changes fail at validation rather than silently producing zero matches.
 *
 * @return array<int, array<string, mixed>>
 */
function feedRecords(array $feed): array
{
    foreach (['vulnerabilities', 'data', 'results'] as $envelope) {
        if (isset($feed[$envelope]) && is_array($feed[$envelope])) {
            $nested = feedRecords($feed[$envelope]);
            if ($nested !== []) {
                return $nested;
            }
        }
    }

    if (isset($feed['software']) && is_array($feed['software'])) {
        return [$feed];
    }

    $records = [];
    foreach ($feed as $key => $value) {
        if (!is_array($value) || !isset($value['software']) || !is_array($value['software'])) {
            continue;
        }
        if (!isset($value['id']) && is_string($key)) {
            $value['id'] = $key;
        }
        $records[] = $value;
    }

    return $records;
}

function validateFeed(array $feed): bool
{
    if (
        ($feed['_meta']['filtered'] ?? false) === true
        && isset($feed['vulnerabilities'])
        && is_array($feed['vulnerabilities'])
    ) {
        return true;
    }

    $records = feedRecords($feed);
    if ($records === []) {
        return false;
    }

    foreach ($records as $record) {
        foreach ($record['software'] ?? [] as $software) {
            if (
                is_array($software)
                && isset($software['type'], $software['slug'])
                && is_string($software['type'])
                && is_string($software['slug'])
            ) {
                return true;
            }
        }
    }

    return false;
}

/**
 * Stream a keyed top-level JSON object one value at a time. The Wordfence feed
 * is over 100 MB; decoding the complete document into PHP arrays can exhaust a
 * small server even though each vulnerability record is modest.
 *
 * @return Generator<string, array<string, mixed>>
 */
function streamTopLevelObject(string $path): Generator
{
    $handle = fopen($path, 'rb');
    if ($handle === false) {
        fail("Unreadable JSON file: {$path}");
    }

    $state = 'root';
    $keyBuffer = '';
    $key = '';
    $valueBuffer = '';
    $depth = 0;
    $inString = false;
    $escaped = false;

    try {
        while (!feof($handle)) {
            $chunk = fread($handle, 1024 * 1024);
            if ($chunk === false) {
                fail("Could not read JSON file: {$path}");
            }
            $length = strlen($chunk);
            for ($index = 0; $index < $length; $index++) {
                $char = $chunk[$index];
                if ($state === 'root') {
                    if (ctype_space($char)) {
                        continue;
                    }
                    if ($char !== '{') {
                        fail("Expected a top-level JSON object: {$path}");
                    }
                    $state = 'before_key';
                    continue;
                }
                if ($state === 'before_key') {
                    if (ctype_space($char) || $char === ',') {
                        continue;
                    }
                    if ($char === '}') {
                        return;
                    }
                    if ($char !== '"') {
                        fail("Expected a JSON object key: {$path}");
                    }
                    $keyBuffer = '"';
                    $escaped = false;
                    $state = 'key';
                    continue;
                }
                if ($state === 'key') {
                    $keyBuffer .= $char;
                    if ($escaped) {
                        $escaped = false;
                    } elseif ($char === '\\') {
                        $escaped = true;
                    } elseif ($char === '"') {
                        $decodedKey = json_decode($keyBuffer, true);
                        if (!is_string($decodedKey)) {
                            fail("Invalid JSON object key: {$path}");
                        }
                        $key = $decodedKey;
                        $state = 'colon';
                    }
                    continue;
                }
                if ($state === 'colon') {
                    if (ctype_space($char)) {
                        continue;
                    }
                    if ($char !== ':') {
                        fail("Expected ':' after JSON object key: {$path}");
                    }
                    $state = 'before_value';
                    continue;
                }
                if ($state === 'before_value') {
                    if (ctype_space($char)) {
                        continue;
                    }
                    if ($char !== '{' && $char !== '[') {
                        fail("Expected a structured vulnerability record: {$path}");
                    }
                    $valueBuffer = $char;
                    $depth = 1;
                    $inString = false;
                    $escaped = false;
                    $state = 'value';
                    continue;
                }
                if ($state === 'value') {
                    $valueBuffer .= $char;
                    if ($inString) {
                        if ($escaped) {
                            $escaped = false;
                        } elseif ($char === '\\') {
                            $escaped = true;
                        } elseif ($char === '"') {
                            $inString = false;
                        }
                        continue;
                    }
                    if ($char === '"') {
                        $inString = true;
                    } elseif ($char === '{' || $char === '[') {
                        $depth++;
                    } elseif ($char === '}' || $char === ']') {
                        $depth--;
                        if ($depth === 0) {
                            $decoded = json_decode($valueBuffer, true);
                            if (!is_array($decoded)) {
                                fail("Invalid vulnerability record in: {$path}");
                            }
                            yield $key => $decoded;
                            $valueBuffer = '';
                            $state = 'before_key';
                        }
                    }
                }
            }
        }
    } finally {
        fclose($handle);
    }

    if ($state !== 'before_key') {
        fail("Truncated JSON file: {$path}");
    }
}

function validateFeedFile(string $path): bool
{
    if (!is_file($path) || !is_readable($path)) {
        return false;
    }
    $threshold = max(
        1,
        (int) (getenv('SECURITY_FEED_STREAM_THRESHOLD_BYTES') ?: 16 * 1024 * 1024)
    );
    if (filesize($path) < $threshold) {
        return validateFeed(readJson($path));
    }
    foreach (streamTopLevelObject($path) as $record) {
        if (validateFeed($record)) {
            return true;
        }
    }
    return false;
}

function installedComponentSet(string $manifestPath): array
{
    if (!is_file($manifestPath) || !is_readable($manifestPath)) {
        fail("Unreadable site manifest: {$manifestPath}");
    }

    $installed = [];
    foreach (file($manifestPath, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
        $parts = explode("\t", $line);
        if (count($parts) < 2 || !is_dir($parts[1])) {
            continue;
        }
        foreach (inventory($parts[1]) as $component) {
            $installed[strtolower($component['type'] . '|' . $component['slug'])] = true;
        }
    }
    return $installed;
}

function filterFeedFileForSites(string $feedPath, string $manifestPath): array
{
    $installed = installedComponentSet($manifestPath);
    $filtered = [];
    $sourceCount = 0;

    $consume = static function (array $record) use (&$filtered, &$sourceCount, $installed): void {
        $sourceCount++;
        $softwareMatches = [];
        foreach ($record['software'] ?? [] as $software) {
            if (!is_array($software)) {
                continue;
            }
            $key = strtolower(
                (string) ($software['type'] ?? '') . '|' . (string) ($software['slug'] ?? '')
            );
            if (isset($installed[$key])) {
                $softwareMatches[] = $software;
            }
        }
        if ($softwareMatches !== []) {
            $record['software'] = $softwareMatches;
            $filtered[] = $record;
        }
    };

    $threshold = max(
        1,
        (int) (getenv('SECURITY_FEED_STREAM_THRESHOLD_BYTES') ?: 16 * 1024 * 1024)
    );
    if (filesize($feedPath) >= $threshold) {
        foreach (streamTopLevelObject($feedPath) as $key => $record) {
            if (!isset($record['id'])) {
                $record['id'] = $key;
            }
            $consume($record);
        }
    } else {
        foreach (feedRecords(readJson($feedPath)) as $record) {
            $consume($record);
        }
    }

    return [
        '_meta' => [
            'filtered' => true,
            'source_records' => $sourceCount,
            'relevant_records' => count($filtered),
        ],
        'vulnerabilities' => $filtered,
    ];
}

function headerValue(string $contents, string $header): string
{
    $quoted = preg_quote($header, '/');
    if (preg_match('/^[ \t\/*#@]*' . $quoted . ':[ \t]*(.+?)\s*$/mi', $contents, $match)) {
        return trim($match[1]);
    }
    return '';
}

function wordpressVersion(string $root): array
{
    $file = $root . '/wp-includes/version.php';
    if (!is_file($file) || !is_readable($file)) {
        return ['', 'en_US'];
    }

    $contents = (string) file_get_contents($file);
    $version = '';
    $locale = 'en_US';
    if (preg_match('/\$wp_version\s*=\s*[\'"]([^\'"]+)[\'"]\s*;/', $contents, $match)) {
        $version = trim($match[1]);
    }
    if (preg_match('/\$wp_local_package\s*=\s*[\'"]([^\'"]+)[\'"]\s*;/', $contents, $match)) {
        $locale = trim($match[1]);
    }

    return [$version, $locale];
}

/**
 * @return array<int, array{type:string,slug:string,name:string,version:string}>
 */
function inventory(string $root): array
{
    [$coreVersion] = wordpressVersion($root);
    $components = [[
        'type' => 'core',
        'slug' => 'wordpress',
        'name' => 'WordPress',
        'version' => $coreVersion,
    ]];

    $pluginsRoot = $root . '/wp-content/plugins';
    if (is_dir($pluginsRoot)) {
        $entries = scandir($pluginsRoot) ?: [];
        sort($entries, SORT_STRING);
        foreach ($entries as $entry) {
            if ($entry === '.' || $entry === '..') {
                continue;
            }
            $path = $pluginsRoot . '/' . $entry;
            $slug = is_dir($path) ? $entry : pathinfo($entry, PATHINFO_FILENAME);
            $candidates = [];
            if (is_dir($path)) {
                foreach (glob($path . '/*.php') ?: [] as $candidate) {
                    if (!is_file($candidate)) {
                        continue;     // a pipe with this name would block the scan forever
                    }
                    $candidates[] = $candidate;
                }
            } elseif (strtolower(pathinfo($path, PATHINFO_EXTENSION)) === 'php') {
                $candidates[] = $path;
            }

            foreach ($candidates as $candidate) {
                $head = (string) file_get_contents($candidate, false, null, 0, 16384);
                $name = headerValue($head, 'Plugin Name');
                if ($name === '') {
                    continue;
                }
                $components[] = [
                    'type' => 'plugin',
                    'slug' => $slug,
                    'name' => $name,
                    'version' => headerValue($head, 'Version'),
                ];
                break;
            }
        }
    }

    $themesRoot = $root . '/wp-content/themes';
    if (is_dir($themesRoot)) {
        $entries = scandir($themesRoot) ?: [];
        sort($entries, SORT_STRING);
        foreach ($entries as $entry) {
            if ($entry === '.' || $entry === '..') {
                continue;
            }
            $style = $themesRoot . '/' . $entry . '/style.css';
            if (!is_file($style)) {
                continue;
            }
            $head = (string) file_get_contents($style, false, null, 0, 16384);
            $name = headerValue($head, 'Theme Name');
            if ($name === '') {
                continue;
            }
            $components[] = [
                'type' => 'theme',
                'slug' => $entry,
                'name' => $name,
                'version' => headerValue($head, 'Version'),
            ];
        }
    }

    return $components;
}

function compareBound(string $version, string $bound, bool $inclusive, bool $lower): bool
{
    if ($bound === '' || $bound === '*') {
        return true;
    }
    $operator = $lower
        ? ($inclusive ? '>=' : '>')
        : ($inclusive ? '<=' : '<');
    return version_compare($version, $bound, $operator);
}

function rangeMatches(string $version, mixed $range): bool
{
    if (!is_array($range)) {
        return is_string($range) && $range === $version;
    }

    $from = $range['from_version'] ?? $range['from'] ?? null;
    $to = $range['to_version'] ?? $range['to'] ?? null;
    if ($from !== null || $to !== null) {
        return compareBound(
            $version,
            (string) ($from ?? '*'),
            (bool) ($range['from_inclusive'] ?? true),
            true
        ) && compareBound(
            $version,
            (string) ($to ?? '*'),
            (bool) ($range['to_inclusive'] ?? true),
            false
        );
    }

    foreach ($range as $nested) {
        if (rangeMatches($version, $nested)) {
            return true;
        }
    }
    return false;
}

function rangeIsUnbounded(mixed $range): bool
{
    if (!is_array($range)) {
        return $range === '*';
    }
    $from = $range['from_version'] ?? $range['from'] ?? null;
    $to = $range['to_version'] ?? $range['to'] ?? null;
    if ($from !== null || $to !== null) {
        return in_array((string) ($from ?? '*'), ['', '*'], true)
            && in_array((string) ($to ?? '*'), ['', '*'], true);
    }
    if ($range === []) {
        return false;
    }
    foreach ($range as $nested) {
        if (!rangeIsUnbounded($nested)) {
            return false;
        }
    }
    return true;
}

function cvssScore(array $record): ?float
{
    $values = [
        $record['cvss']['score'] ?? null,
        $record['cvss']['cvss_score'] ?? null,
        $record['cvss_score'] ?? null,
    ];
    foreach ($values as $value) {
        if (is_numeric($value)) {
            return (float) $value;
        }
    }
    return null;
}

function vulnerabilitySeverity(array $record): string
{
    $score = cvssScore($record);
    if ($score === null) {
        return 'high';
    }
    return match (true) {
        $score >= 9.0 => 'critical',
        $score >= 7.0 => 'high',
        $score >= 4.0 => 'moderate',
        default => 'low',
    };
}

/**
 * @param array<int, array{type:string,slug:string,name:string,version:string}> $components
 * @return array<int, array<string, mixed>>
 */
function matchVulnerabilities(array $components, array $feed): array
{
    $findings = [];
    foreach (feedRecords($feed) as $record) {
        foreach ($record['software'] ?? [] as $software) {
            if (!is_array($software)) {
                continue;
            }
            $type = strtolower((string) ($software['type'] ?? ''));
            $slug = strtolower((string) ($software['slug'] ?? ''));
            foreach ($components as $component) {
                if (
                    $type !== strtolower($component['type'])
                    || $slug !== strtolower($component['slug'])
                    || $component['version'] === ''
                    || !rangeMatches($component['version'], $software['affected_versions'] ?? [])
                ) {
                    continue;
                }

                $id = (string) ($record['id'] ?? $record['cve'] ?? sha1(json_encode($record)));
                $title = (string) ($record['title'] ?? 'Known vulnerability');
                $patched = $software['patched_versions'] ?? [];
                if (!is_array($patched)) {
                    $patched = [$patched];
                }
                $patched = array_values(array_filter(array_map('strval', $patched)));
                $affectedVersions = $software['affected_versions'] ?? [];
                $patchAvailable = $patched !== [];
                $actionability = (
                    strtolower($component['type']) === 'core'
                    && rangeIsUnbounded($affectedVersions)
                    && !$patchAvailable
                )
                    ? 'monitor_unpatched_core'
                    : ($patchAvailable ? 'update_or_backport' : 'mitigation_required');
                $findings[] = [
                    'id' => 'vulnerability:' . $id . ':' . $component['type'] . ':' . $component['slug'],
                    'category' => 'vulnerability',
                    'severity' => vulnerabilitySeverity($record),
                    'confidence' => 'high',
                    'version_match_confidence' => 'high',
                    'applicability' => 'not_assessed',
                    'exploitation_detected' => false,
                    'actionability' => $actionability,
                    'message' => $title,
                    'component' => $component,
                    'cve' => (string) ($record['cve'] ?? ''),
                    'cvss' => cvssScore($record),
                    'affected_versions' => $affectedVersions,
                    'patch_status' => $patchAvailable
                        ? 'reported_by_wordfence'
                        : 'not_reported_by_wordfence',
                    'patch_available' => $patchAvailable,
                    'fixed_in' => $patched,
                    'patched_versions' => $patched,
                    'source' => 'wordfence',
                ];
            }
        }
    }
    return $findings;
}

function relativePath(string $root, string $path): string
{
    return ltrim(substr($path, strlen(rtrim($root, '/'))), '/');
}

/**
 * @return Generator<int, SplFileInfo>
 */
function safeTreeFiles(string $path, string $siteRoot, array &$errors): Generator
{
    if (!is_dir($path) || !is_readable($path)) {
        $errors[] = [
            'code' => 'unreadable_directory',
            'message' => 'Directory is unreadable: ' . relativePath($siteRoot, $path),
        ];
        return;
    }

    $reported = [];
    try {
        $directory = new RecursiveDirectoryIterator($path, FilesystemIterator::SKIP_DOTS);
        $filter = new RecursiveCallbackFilterIterator(
            $directory,
            static function (SplFileInfo $entry) use (&$errors, &$reported, $siteRoot): bool {
                if ($entry->isLink() && $entry->isDir()) {
                    return false;
                }
                if ($entry->isDir() && !is_readable($entry->getPathname())) {
                    $relative = relativePath($siteRoot, $entry->getPathname());
                    if (
                        inactiveStoragePath($relative)
                        || uploadStoragePath($relative)
                    ) {
                        return false;
                    }
                    if (!isset($reported[$relative])) {
                        $errors[] = [
                            'code' => 'unreadable_directory',
                            'message' => "Directory is unreadable: {$relative}",
                        ];
                        $reported[$relative] = true;
                    }
                    return false;
                }
                return true;
            }
        );
        $iterator = new RecursiveIteratorIterator(
            $filter,
            RecursiveIteratorIterator::LEAVES_ONLY,
            RecursiveIteratorIterator::CATCH_GET_CHILD
        );
        foreach ($iterator as $file) {
            if ($file instanceof SplFileInfo) {
                yield $file;
            }
        }
    } catch (UnexpectedValueException $exception) {
        $errors[] = [
            'code' => 'unreadable_directory',
            'message' => 'Directory traversal failed: '
                . relativePath($siteRoot, $path)
                . ' (' . $exception->getMessage() . ')',
        ];
    }
}

function inactiveStoragePath(string $relative): bool
{
    foreach ([
        'wp-content/cache/',
        'wp-content/upgrade/',
        'wp-content/backup/',
        'wp-content/backups/',
    ] as $prefix) {
        if (str_starts_with($relative, $prefix)) {
            return true;
        }
    }
    return false;
}

function uploadStoragePath(string $relative): bool
{
    $normalized = '/' . trim(str_replace('\\', '/', $relative), '/') . '/';
    return str_contains($normalized, '/wp-content/uploads/');
}

function harmlessPhpPlaceholder(string $contents): bool
{
    foreach (token_get_all($contents) as $token) {
        if (is_string($token)) {
            if (trim($token) !== '') {
                return false;
            }
            continue;
        }
        if (!in_array($token[0], [
            T_OPEN_TAG,
            T_CLOSE_TAG,
            T_WHITESPACE,
            T_COMMENT,
            T_DOC_COMMENT,
            T_INLINE_HTML,
        ], true) || ($token[0] === T_INLINE_HTML && trim($token[1]) !== '')) {
            return false;
        }
    }
    return true;
}

function permissionMode(string $path): ?int
{
    $permissions = @fileperms($path);
    return $permissions === false ? null : ($permissions & 0777);
}

function decodePhpStringLiteral(string $literal): string
{
    if (strlen($literal) < 2) {
        return '';
    }
    $quote = $literal[0];
    $value = substr($literal, 1, -1);
    if ($quote === "'") {
        return str_replace(["\\\\", "\\'"], ["\\", "'"], $value);
    }
    return stripcslashes($value);
}

function nextConfigToken(array $tokens, int &$index): mixed
{
    $ignored = [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT];
    while (++$index < count($tokens)) {
        $token = $tokens[$index];
        if (!is_array($token) || !in_array($token[0], $ignored, true)) {
            return $token;
        }
    }
    return null;
}

/**
 * Parse define() calls without loading WordPress or executing wp-config.php.
 * Values are retained only in memory and are never copied into findings.
 */
function wpConfigDefinitions(string $contents): array
{
    $definitions = [];
    $tokens = token_get_all($contents);
    for ($index = 0; $index < count($tokens); $index++) {
        $token = $tokens[$index];
        if (
            !is_array($token)
            || $token[0] !== T_STRING
            || strtolower($token[1]) !== 'define'
        ) {
            continue;
        }
        $cursor = $index;
        if (nextConfigToken($tokens, $cursor) !== '(') {
            continue;
        }
        $nameToken = nextConfigToken($tokens, $cursor);
        if (!is_array($nameToken) || $nameToken[0] !== T_CONSTANT_ENCAPSED_STRING) {
            continue;
        }
        $name = decodePhpStringLiteral($nameToken[1]);
        if (nextConfigToken($tokens, $cursor) !== ',') {
            continue;
        }
        $valueToken = nextConfigToken($tokens, $cursor);
        $afterValue = nextConfigToken($tokens, $cursor);
        if ($afterValue !== ')') {
            $definitions[$name] = ['kind' => 'dynamic'];
        } elseif (is_array($valueToken) && $valueToken[0] === T_CONSTANT_ENCAPSED_STRING) {
            $definitions[$name] = [
                'kind' => 'string',
                'value' => decodePhpStringLiteral($valueToken[1]),
            ];
        } elseif (
            is_array($valueToken)
            && $valueToken[0] === T_STRING
            && in_array(strtolower($valueToken[1]), ['true', 'false'], true)
        ) {
            $definitions[$name] = [
                'kind' => 'boolean',
                'value' => strtolower($valueToken[1]) === 'true',
            ];
        } elseif (
            is_array($valueToken)
            && $valueToken[0] === T_LNUMBER
            && in_array($valueToken[1], ['0', '1'], true)
        ) {
            $definitions[$name] = [
                'kind' => 'boolean',
                'value' => $valueToken[1] === '1',
            ];
        } else {
            $definitions[$name] = ['kind' => 'dynamic'];
        }
    }
    return $definitions;
}

function configBoolean(array $definitions, string $name): ?bool
{
    $definition = $definitions[$name] ?? null;
    return is_array($definition) && ($definition['kind'] ?? '') === 'boolean'
        ? (bool) $definition['value']
        : null;
}

function wpConfigFindings(string $config): array
{
    if (!is_file($config) || !is_readable($config)) {
        return [];
    }
    $contents = file_get_contents($config);
    if (!is_string($contents)) {
        return [];
    }
    $definitions = wpConfigDefinitions($contents);
    $findings = [];
    $requiredSalts = [
        'AUTH_KEY',
        'SECURE_AUTH_KEY',
        'LOGGED_IN_KEY',
        'NONCE_KEY',
        'AUTH_SALT',
        'SECURE_AUTH_SALT',
        'LOGGED_IN_SALT',
        'NONCE_SALT',
    ];
    $missing = $placeholder = $short = $dynamic = [];
    $literalValues = [];
    foreach ($requiredSalts as $name) {
        $definition = $definitions[$name] ?? null;
        if (!is_array($definition)) {
            $missing[] = $name;
            continue;
        }
        if (($definition['kind'] ?? '') !== 'string') {
            $dynamic[] = $name;
            continue;
        }
        $value = (string) ($definition['value'] ?? '');
        $literalValues[$name] = $value;
        if (
            $value === ''
            || stripos($value, 'put your unique phrase here') !== false
        ) {
            $placeholder[] = $name;
        } elseif (strlen($value) < 32) {
            $short[] = $name;
        }
    }
    $duplicates = [];
    foreach (array_count_values($literalValues) as $value => $count) {
        if ($value !== '' && $count > 1) {
            $duplicates = array_merge(
                $duplicates,
                array_keys($literalValues, $value, true)
            );
        }
    }
    $duplicates = array_values(array_unique($duplicates));
    if ($missing !== [] || $placeholder !== [] || $short !== [] || $duplicates !== []) {
        $findings[] = [
            'id' => 'weak-wordpress-auth-secrets',
            'category' => 'configuration',
            'severity' => 'high',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'WordPress authentication keys or salts are missing, weak, placeholder, or duplicated',
            'path' => 'wp-config.php',
            'details' => [
                'missing_names' => $missing,
                'placeholder_names' => $placeholder,
                'short_names' => $short,
                'duplicate_names' => $duplicates,
            ],
            'recommended_fix' => 'Replace all eight authentication keys and salts with unique, high-entropy values, then require users to sign in again.',
        ];
    }
    if ($dynamic !== []) {
        $findings[] = [
            'id' => 'dynamic-wordpress-auth-secrets',
            'category' => 'observation',
            'severity' => 'low',
            'confidence' => 'high',
            'actionability' => 'observation_only',
            'message' => 'Some WordPress authentication keys or salts are defined dynamically and their strength was not assessed',
            'path' => 'wp-config.php',
            'names' => $dynamic,
        ];
    }

    if (configBoolean($definitions, 'ALLOW_UNFILTERED_UPLOADS') === true) {
        $findings[] = [
            'id' => 'unfiltered-uploads-enabled',
            'category' => 'configuration',
            'severity' => 'high',
            'confidence' => 'high',
            'actionability' => 'immediate',
            'message' => 'ALLOW_UNFILTERED_UPLOADS is enabled',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Set ALLOW_UNFILTERED_UPLOADS to false unless a tightly controlled, documented workflow requires it.',
        ];
    }
    if (configBoolean($definitions, 'WP_ALLOW_REPAIR') === true) {
        $findings[] = [
            'id' => 'database-repair-enabled',
            'category' => 'configuration',
            'severity' => 'high',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'WP_ALLOW_REPAIR is enabled in production',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Remove WP_ALLOW_REPAIR or set it to false immediately after database maintenance.',
        ];
    }
    if (configBoolean($definitions, 'WP_DEBUG_DISPLAY') === true) {
        $findings[] = [
            'id' => 'debug-display-enabled',
            'category' => 'configuration',
            'severity' => 'moderate',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'WP_DEBUG_DISPLAY is enabled and may expose sensitive diagnostics',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Set WP_DEBUG_DISPLAY to false on production sites and send diagnostics to a protected log.',
        ];
    }
    if (configBoolean($definitions, 'WP_DEBUG') === true) {
        $displayDisabled = configBoolean($definitions, 'WP_DEBUG_DISPLAY') === false;
        $findings[] = [
            'id' => 'wordpress-debug-enabled',
            'category' => 'configuration',
            'severity' => $displayDisabled ? 'moderate' : 'high',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => $displayDisabled
                ? 'WP_DEBUG is enabled in production'
                : 'WP_DEBUG is enabled without explicitly disabling browser output',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Disable WP_DEBUG in production, or explicitly disable display and send any temporary diagnostics to a protected log.',
        ];
    }
    if (configBoolean($definitions, 'WP_DEBUG_LOG') === true) {
        $findings[] = [
            'id' => 'default-wordpress-debug-log-enabled',
            'category' => 'configuration',
            'severity' => 'moderate',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'WP_DEBUG_LOG is enabled with its default public-path behavior',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Disable production debug logging or configure a protected log path outside the public document root.',
        ];
    }
    if (configBoolean($definitions, 'DISALLOW_FILE_EDIT') !== true) {
        $findings[] = [
            'id' => 'wordpress-dashboard-file-editor-enabled',
            'category' => 'observation',
            'severity' => 'low',
            'confidence' => 'medium',
            'actionability' => 'observation_only',
            'message' => 'The WordPress dashboard file editor is not explicitly disabled',
            'path' => 'wp-config.php',
            'guidance' => 'For defense in depth, define DISALLOW_FILE_EDIT as true after confirming the deployment workflow does not rely on it.',
        ];
    }

    $dbUser = $definitions['DB_USER'] ?? null;
    if (
        is_array($dbUser)
        && ($dbUser['kind'] ?? '') === 'string'
        && strtolower((string) ($dbUser['value'] ?? '')) === 'root'
    ) {
        $findings[] = [
            'id' => 'privileged-database-account',
            'category' => 'configuration',
            'severity' => 'high',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'WordPress is configured to use a privileged database account',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Use a dedicated database account limited to this site database and only the privileges WordPress requires.',
        ];
    }
    $dbPassword = $definitions['DB_PASSWORD'] ?? null;
    if (
        is_array($dbPassword)
        && ($dbPassword['kind'] ?? '') === 'string'
        && (string) ($dbPassword['value'] ?? '') === ''
    ) {
        $findings[] = [
            'id' => 'empty-database-password',
            'category' => 'configuration',
            'severity' => 'critical',
            'confidence' => 'high',
            'actionability' => 'immediate',
            'message' => 'WordPress is configured with an empty database password',
            'path' => 'wp-config.php',
            'recommended_fix' => 'Set a strong unique database password, update wp-config.php securely, and verify database access restrictions.',
        ];
    }
    return $findings;
}

function hardeningFindings(string $root): array
{
    $findings = [];
    $config = $root . '/wp-config.php';
    $mode = permissionMode($config);
    if ($mode !== null && ($mode & 0002) !== 0) {
        $findings[] = [
            'id' => 'world-writable-wp-config',
            'category' => 'configuration',
            'severity' => 'critical',
            'confidence' => 'high',
            'actionability' => 'immediate',
            'message' => 'wp-config.php is writable by every local user',
            'path' => 'wp-config.php',
            'mode' => sprintf('%04o', $mode),
            'recommended_fix' => 'Change wp-config.php to mode 0640 or stricter while preserving PHP read access.',
        ];
    }
    if ($mode !== null && ($mode & 0004) !== 0) {
        $findings[] = [
            'id' => 'other-readable-wp-config',
            'category' => 'configuration',
            'severity' => 'moderate',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'wp-config.php is readable by users outside its owner and group',
            'path' => 'wp-config.php',
            'mode' => sprintf('%04o', $mode),
            'recommended_fix' => 'Change wp-config.php to mode 0640 or stricter while preserving PHP read access.',
        ];
    }
    $findings = array_merge($findings, wpConfigFindings($config));

    foreach ([
        '' => 'WordPress document root',
        'wp-admin' => 'WordPress admin code directory',
        'wp-includes' => 'WordPress core code directory',
        'wp-content/plugins' => 'plugin code directory',
        'wp-content/themes' => 'theme code directory',
        'wp-content/uploads' => 'uploads directory',
    ] as $relative => $label) {
        $path = $relative === '' ? $root : $root . '/' . $relative;
        if (!is_dir($path)) {
            continue;
        }
        $mode = permissionMode($path);
        if ($mode === null || ($mode & 0002) === 0) {
            continue;
        }
        $codeDirectory = $relative !== 'wp-content/uploads';
        $findings[] = [
            'id' => 'world-writable-directory:' . sha1($relative),
            'category' => 'configuration',
            'severity' => $codeDirectory ? 'critical' : 'high',
            'confidence' => 'high',
            'actionability' => $codeDirectory ? 'immediate' : 'prompt',
            'message' => "{$label} is writable by every local user",
            'path' => $relative === '' ? '.' : $relative,
            'mode' => sprintf('%04o', $mode),
            'recommended_fix' => 'Remove world-write permission and retain only the owner/group access required by PHP and deployment.',
        ];
    }

    $sensitive = [];
    foreach ([
        $root . '/wp-config.php.*',
        $root . '/wp-config.php~',
        $root . '/.env',
        $root . '/.env.*',
        $root . '/*.sql',
        $root . '/*.sql.gz',
        $root . '/*.sql.zip',
        $root . '/*backup*.zip',
        $root . '/*backup*.tar.gz',
    ] as $pattern) {
        foreach (glob($pattern) ?: [] as $path) {
            if (is_file($path)) {
                $sensitive[$path] = true;
            }
        }
    }
    foreach (array_keys($sensitive) as $path) {
        $relative = relativePath($root, $path);
        if (in_array($relative, ['.env.example', '.env.sample', '.env.dist'], true)) {
            continue;
        }
        $critical = preg_match(
            '/^(?:wp-config\.php(?:[.~].*)?|\.env(?:\..*)?|.*\.sql(?:\.(?:gz|zip))?)$/i',
            $relative
        ) === 1;
        $findings[] = [
            'id' => 'sensitive-artifact-in-docroot:' . sha1($relative),
            'category' => 'configuration',
            'severity' => $critical ? 'critical' : 'high',
            'confidence' => 'high',
            'actionability' => $critical ? 'immediate' : 'prompt',
            'message' => 'Potential configuration or backup artifact is stored in the public document root',
            'path' => $relative,
            'recommended_fix' => 'Move the artifact outside the document root or remove it after confirming that it is no longer needed.',
        ];
    }

    if (is_dir($root . '/.git') || is_file($root . '/.git')) {
        $findings[] = [
            'id' => 'version-control-metadata-in-docroot',
            'category' => 'configuration',
            'severity' => 'high',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => 'Git metadata is stored in the public document root',
            'path' => '.git',
            'recommended_fix' => 'Move repository metadata outside the public document root and deny web access to dotfiles at the server layer.',
        ];
    }

    foreach ([
        '.htpasswd',
        'id_rsa',
        'id_ed25519',
        '*.pem',
        '*.key',
    ] as $pattern) {
        foreach (glob($root . '/' . $pattern) ?: [] as $path) {
            if (!is_file($path) || !is_readable($path)) {
                continue;
            }
            $relative = relativePath($root, $path);
            $isPasswordFile = $relative === '.htpasswd';
            $head = $isPasswordFile
                ? ''
                : (string) file_get_contents($path, false, null, 0, 4096);
            if (
                !$isPasswordFile
                && preg_match(
                    '/-----BEGIN (?:RSA |EC |DSA |OPENSSH )?PRIVATE KEY-----/',
                    $head
                ) !== 1
            ) {
                continue;
            }
            $findings[] = [
                'id' => 'public-credential-file:' . sha1($relative),
                'category' => 'configuration',
                'severity' => 'critical',
                'confidence' => 'high',
                'actionability' => 'immediate',
                'message' => 'A credential or private-key file is stored in the public document root',
                'path' => $relative,
                'recommended_fix' => 'Move the credential outside the public document root, deny web access, and rotate it if public access cannot be ruled out.',
            ];
        }
    }

    foreach ([
        'wp-content/debug.log' => 'WordPress debug log',
        'error_log' => 'PHP error log',
        'php_errors.log' => 'PHP error log',
        'wp-content/error_log' => 'PHP error log',
        'wp-content/php_errors.log' => 'PHP error log',
    ] as $relative => $label) {
        $log = $root . '/' . $relative;
        if (!is_file($log) || (int) @filesize($log) <= 0) {
            continue;
        }
        $findings[] = [
            'id' => 'public-error-log:' . sha1($relative),
            'category' => 'configuration',
            'severity' => 'high',
            'confidence' => 'high',
            'actionability' => 'prompt',
            'message' => "A non-empty {$label} is stored under the public document root",
            'path' => $relative,
            'recommended_fix' => 'Move logging outside the public document root or deny web access, then preserve or remove the existing log as appropriate.',
        ];
    }

    return $findings;
}

function executablePhpView(string $contents): string
{
    $ignored = [
        T_COMMENT,
        T_DOC_COMMENT,
        T_CONSTANT_ENCAPSED_STRING,
        T_ENCAPSED_AND_WHITESPACE,
        T_INLINE_HTML,
        T_START_HEREDOC,
        T_END_HEREDOC,
    ];
    $view = '';
    foreach (token_get_all($contents) as $token) {
        if (!is_array($token)) {
            $view .= $token;
        } elseif (in_array($token[0], $ignored, true)) {
            $view .= ' ';
        } else {
            $view .= $token[1];
        }
    }
    return $view;
}

/**
 * @return array{0:array<int,array<string,mixed>>,1:array<int,array<string,string>>}
 */
function scanIndicators(string $root): array
{
    $findings = [];
    $errors = [];
    $count = 0;
    $uploadPhpCount = 0;
    $uploadPhpSamples = [];
    $reportedWritableDirectories = [];
    $maxFiles = max(1000, (int) (getenv('SECURITY_MAX_FILES') ?: 100000));
    $extensions = ['php', 'phtml', 'phar', 'php5', 'php7', 'php8'];
    $patterns = [
        'eval-base64' => '/\beval\s*\(\s*base64_decode\s*\(/i',
        'request-command-execution' => '/\b(?:assert|system|shell_exec|passthru)\s*\(\s*\$_(?:GET|POST|REQUEST|COOKIE)\b/i',
        'preg-replace-e' => '/\bpreg_replace\s*\([^,\r\n]*\/e[\'"]/i',
    ];

    foreach (safeTreeFiles($root, $root, $errors) as $file) {
        if (!$file->isFile() || $file->isLink()) {
            continue;
        }
        $count++;
        if ($count > $maxFiles) {
            $errors[] = [
                'code' => 'file_limit_exceeded',
                'message' => "Stopped after {$maxFiles} files",
            ];
            break;
        }

        $path = $file->getPathname();
        $relative = relativePath($root, $path);
        if (inactiveStoragePath($relative)) {
            continue;
        }
        $extension = strtolower(pathinfo($path, PATHINFO_EXTENSION));
        if (!in_array($extension, $extensions, true)) {
            continue;
        }
        $uploadStorage = uploadStoragePath($relative);
        if (!is_readable($path)) {
            if ($uploadStorage) {
                continue;
            }
            $errors[] = [
                'code' => 'unreadable_file',
                'message' => "PHP file is unreadable: {$relative}",
            ];
            continue;
        }
        $parent = dirname($path);
        $parentMode = permissionMode($parent);
        $relativeParent = relativePath($root, $parent);
        if (
            $parentMode !== null
            && ($parentMode & 0002) !== 0
            && !isset($reportedWritableDirectories[$relativeParent])
        ) {
            $findings[] = [
                'id' => 'world-writable-code-directory:' . sha1($relativeParent),
                'category' => 'configuration',
                'severity' => 'critical',
                'confidence' => 'high',
                'actionability' => 'immediate',
                'message' => 'A directory containing PHP code is writable by every local user',
                'path' => $relativeParent,
                'mode' => sprintf('%04o', $parentMode),
                'recommended_fix' => 'Remove world-write permission and verify the directory contents against trusted sources.',
            ];
            $reportedWritableDirectories[$relativeParent] = true;
        }
        $mode = permissionMode($path);
        if (
            $relative !== 'wp-config.php'
            && $mode !== null
            && ($mode & 0002) !== 0
        ) {
            $findings[] = [
                'id' => 'world-writable-php:' . sha1($relative),
                'category' => 'configuration',
                'severity' => 'critical',
                'confidence' => 'high',
                'actionability' => 'immediate',
                'message' => 'A PHP file is writable by every local user',
                'path' => $relative,
                'mode' => sprintf('%04o', $mode),
                'recommended_fix' => 'Remove world-write permission and verify the file against a trusted source.',
            ];
        }

        $rawContents = $file->getSize() <= 2 * 1024 * 1024
            ? (string) file_get_contents($path)
            : '';
        if ($uploadStorage) {
            if ($rawContents !== '' && harmlessPhpPlaceholder($rawContents)) {
                continue;
            }
            $uploadPhpCount++;
            if (count($uploadPhpSamples) < 5) {
                $uploadPhpSamples[] = $relative;
            }
            // Uploads are content storage, not active WordPress code. Report
            // PHP there for review without interpreting archived code as proof
            // of execution.
            continue;
        }

        if ($rawContents === '') {
            continue;
        }
        $contents = executablePhpView($rawContents);
        foreach ($patterns as $name => $pattern) {
            if (!preg_match($pattern, $contents)) {
                continue;
            }
            $findings[] = [
                'id' => 'malware-pattern:' . $name . ':' . sha1($relative),
                'category' => 'indicator',
                'severity' => 'critical',
                'confidence' => 'high',
                'message' => "High-risk PHP pattern detected: {$name}",
                'path' => $relative,
            ];
        }
    }
    if ($uploadPhpCount > 0) {
        $findings[] = [
            'id' => 'php-in-uploads',
            'category' => 'indicator',
            'severity' => 'moderate',
            'confidence' => 'low',
            'actionability' => 'review',
            'message' => "{$uploadPhpCount} unexpected PHP-like file(s) found in uploads",
            'count' => $uploadPhpCount,
            'sample_paths' => $uploadPhpSamples,
        ];
    }
    return [$findings, $errors];
}

function checksumCacheName(string $type, string $slug, string $version): string
{
    return $type . '-' . sha1($slug . '|' . $version) . '.json';
}

/**
 * WordPress.org records every accepted hash for a file, not one. A release that
 * is amended after publication keeps the original hash and adds the amended one,
 * so comparing against a single value reports the amended build as tampered.
 * Each entry is [algorithm, accepted hashes].
 *
 * @return array<string, array{0:string,1:array<int,string>}>
 */
function expectedChecksums(array $json): array
{
    $files = $json['checksums'] ?? $json['files'] ?? [];
    if (!is_array($files)) {
        return [];
    }

    $expected = [];
    foreach ($files as $path => $hashData) {
        if (is_string($hashData)) {
            $expected[(string) $path] = ['md5', acceptedHashes($hashData)];
            continue;
        }
        if (!is_array($hashData)) {
            continue;
        }
        foreach (['sha256', 'md5'] as $algorithm) {
            $hashes = acceptedHashes($hashData[$algorithm] ?? null);
            if ($hashes !== []) {
                $expected[(string) $path] = [$algorithm, $hashes];
                break;
            }
        }
    }
    return $expected;
}

/**
 * A manifest value is a single hash or a list of accepted hashes.
 *
 * @return array<int, string>
 */
function acceptedHashes(mixed $value): array
{
    $hashes = [];
    foreach ((array) $value as $hash) {
        if (is_string($hash) && $hash !== '') {
            $hashes[] = strtolower($hash);
        }
    }
    return $hashes;
}

/**
 * @return array<int, array<string, mixed>>
 */
function verifyChecksums(
    string $root,
    string $componentRoot,
    array $expected,
    string $label,
    bool $onlyExecutableMissing = false
): array
{
    $findings = [];
    foreach ($expected as $relative => $entry) {
        [$algorithm, $hashes] = $entry;
        $basename = strtolower(basename((string) $relative));
        if (
            preg_match(
                '/^(?:readme|license|licence|changelog)(?:\.(?:txt|md|markdown|html?|rst))?$/',
                $basename
            ) === 1
        ) {
            continue;
        }
        $path = $componentRoot . '/' . $relative;
        if (!is_file($path)) {
            if ($onlyExecutableMissing && strtolower(pathinfo($relative, PATHINFO_EXTENSION)) !== 'php') {
                continue;
            }
            $findings[] = [
                'id' => 'checksum-missing:' . sha1($label . '|' . $relative),
                'category' => 'integrity',
                'severity' => 'high',
                'confidence' => 'high',
                'message' => "Expected {$label} file is missing",
                'path' => relativePath($root, $path),
            ];
            continue;
        }
        if (!in_array(strtolower((string) hash_file($algorithm, $path)), $hashes, true)) {
            $findings[] = [
                'id' => 'checksum-mismatch:' . sha1($label . '|' . $relative),
                'category' => 'integrity',
                'severity' => 'high',
                'confidence' => 'high',
                'message' => "{$label} file differs from its official checksum",
                'path' => relativePath($root, $path),
            ];
        }
    }
    return $findings;
}

function unexpectedChecksummedFiles(
    string $siteRoot,
    string $componentRoot,
    array $expected,
    string $label,
    array &$errors
): array {
    if (!is_dir($componentRoot)) {
        return [];
    }
    $expectedPaths = [];
    foreach (array_keys($expected) as $path) {
        // ltrim() takes a character mask, which strips the dot from a dotfile.
        $normalised = preg_replace('#^(?:\./)+#', '', str_replace('\\', '/', (string) $path));
        $expectedPaths[(string) $normalised] = true;
    }
    $findings = [];
    $securityExtensions = ['php', 'phtml', 'phar', 'php5', 'php7', 'php8', 'js', 'mjs'];
    foreach (safeTreeFiles($componentRoot, $siteRoot, $errors) as $file) {
        if (!$file->isFile() || $file->isLink()) {
            continue;
        }
        $relative = relativePath($componentRoot, $file->getPathname());
        if (
            isset($expectedPaths[$relative])
            || !in_array(strtolower($file->getExtension()), $securityExtensions, true)
        ) {
            continue;
        }
        $findings[] = [
            'id' => 'checksum-unexpected:' . sha1($label . '|' . $relative),
            'category' => 'integrity',
            'severity' => 'high',
            'confidence' => 'high',
            'message' => "Unexpected executable {$label} file is not present in the official checksum manifest",
            'path' => relativePath($siteRoot, $file->getPathname()),
        ];
    }
    return $findings;
}

/**
 * @return array{0:array<int,array<string,mixed>>,1:array<int,array<string,string>>}
 */
function scanChecksums(string $root, array $components, string $cacheDir): array
{
    $findings = [];
    $errors = [];
    [$coreVersion, $locale] = wordpressVersion($root);
    $coreCache = $cacheDir . '/' . checksumCacheName('core', $locale, $coreVersion);
    if ($coreVersion === '' || !is_file($coreCache)) {
        $errors[] = [
            'code' => 'core_checksums_unavailable',
            'message' => 'Official WordPress core checksums are unavailable',
        ];
    } else {
        $expected = expectedChecksums(readJson($coreCache));
        if ($expected === []) {
            $errors[] = [
                'code' => 'core_checksums_invalid',
                'message' => 'Official WordPress core checksum response contained no files',
            ];
        } else {
            $expected = array_filter(
                $expected,
                static fn (array $entry, string $path): bool => !str_starts_with($path, 'wp-content/'),
                ARRAY_FILTER_USE_BOTH
            );
            $findings = array_merge(
                $findings,
                verifyChecksums($root, $root, $expected, 'WordPress core', true)
            );

            foreach (['wp-admin', 'wp-includes'] as $directory) {
                $base = $root . '/' . $directory;
                if (!is_dir($base)) {
                    continue;
                }
                foreach (safeTreeFiles($base, $root, $errors) as $file) {
                    if (!$file->isFile() || strtolower($file->getExtension()) !== 'php') {
                        continue;
                    }
                    $relative = relativePath($root, $file->getPathname());
                    if (!array_key_exists($relative, $expected)) {
                        $findings[] = [
                            'id' => 'unexpected-core-php:' . sha1($relative),
                            'category' => 'integrity',
                            'severity' => 'critical',
                            'confidence' => 'high',
                            'message' => 'Unexpected PHP file found in a WordPress core directory',
                            'path' => $relative,
                        ];
                    }
                }
            }
        }
    }

    foreach ($components as $component) {
        if ($component['type'] !== 'plugin' || $component['version'] === '') {
            continue;
        }
        $cache = $cacheDir . '/' . checksumCacheName(
            'plugin',
            $component['slug'],
            $component['version']
        );
        if (is_file($cache . '.unavailable')) {
            continue; // Premium/custom plugins legitimately have no WordPress.org checksums.
        }
        if (!is_file($cache)) {
            $errors[] = [
                'code' => 'plugin_checksums_unavailable',
                'message' => "Plugin checksums unavailable: {$component['slug']} {$component['version']}",
            ];
            continue;
        }
        $expected = expectedChecksums(readJson($cache));
        if ($expected === []) {
            continue;
        }
        $componentRoot = $root . '/wp-content/plugins/' . $component['slug'];
        if (!is_dir($componentRoot)) {
            $componentRoot = $root . '/wp-content/plugins';
        }
        $findings = array_merge(
            $findings,
            verifyChecksums(
                $root,
                $componentRoot,
                $expected,
                "plugin {$component['slug']}"
            )
        );
        $exactComponentRoot = $root . '/wp-content/plugins/' . $component['slug'];
        if (is_dir($exactComponentRoot)) {
            $findings = array_merge(
                $findings,
                unexpectedChecksummedFiles(
                    $root,
                    $exactComponentRoot,
                    $expected,
                    "plugin {$component['slug']}",
                    $errors
                )
            );
        }
    }

    return [$findings, $errors];
}

function siteVerdict(array $findings, array $errors, bool $quiet = false): string
{
    $hasLowConfidenceIndicator = false;
    $hasObservation = false;
    $hasCoreAdvisory = false;
    $hasConfigurationReview = false;
    foreach ($findings as $finding) {
        if (
            $finding['category'] === 'indicator'
            && $finding['severity'] === 'critical'
            && $finding['confidence'] === 'high'
        ) {
            return 'LIKELY_COMPROMISED';
        }
    }
    if ($quiet) {
        foreach ($findings as $finding) {
            if ($finding['category'] === 'integrity') {
                return 'SUSPICIOUS';
            }
            if ($finding['category'] === 'indicator') {
                if (($finding['confidence'] ?? '') === 'low') {
                    $hasLowConfidenceIndicator = true;
                } else {
                    return 'SUSPICIOUS';
                }
            }
        }
        if ($errors !== []) {
            return 'SCAN_INCOMPLETE';
        }
        return $hasLowConfidenceIndicator ? 'REVIEW' : 'NO_INDICATORS';
    }
    foreach ($findings as $finding) {
        if ($finding['category'] === 'integrity') {
            return 'SUSPICIOUS';
        }
        if ($finding['category'] === 'configuration') {
            if (in_array($finding['severity'] ?? '', ['critical', 'high'], true)) {
                return 'SUSPICIOUS';
            }
            $hasConfigurationReview = true;
        }
        if ($finding['category'] === 'indicator') {
            if (($finding['confidence'] ?? '') === 'low') {
                $hasLowConfidenceIndicator = true;
            } else {
                return 'SUSPICIOUS';
            }
        }
    }
    foreach ($findings as $finding) {
        if (
            $finding['category'] === 'vulnerability'
            && ($finding['actionability'] ?? '') !== 'monitor_unpatched_core'
        ) {
            return 'EXPOSED';
        }
        if (
            $finding['category'] === 'vulnerability'
            && ($finding['actionability'] ?? '') === 'monitor_unpatched_core'
        ) {
            $hasCoreAdvisory = true;
        }
        if ($finding['category'] === 'observation') {
            $hasObservation = true;
        }
    }
    if ($errors !== []) {
        return 'SCAN_INCOMPLETE';
    }
    if ($hasLowConfidenceIndicator || $hasConfigurationReview) {
        return 'REVIEW';
    }
    if ($hasCoreAdvisory || $hasObservation) {
        return 'ADVISORY';
    }
    return 'NO_INDICATORS';
}

function feedReportedFixedVersions(array $findings): array
{
    $versions = [];
    foreach ($findings as $finding) {
        foreach ($finding['patched_versions'] ?? [] as $version) {
            $version = (string) $version;
            if ($version !== '') {
                $versions[$version] = true;
            }
        }
    }
    $versions = array_keys($versions);
    usort($versions, static fn (string $left, string $right): int => version_compare($left, $right));
    return $versions;
}

function lowestFeedReportedClearVersion(array $findings): ?string
{
    $installed = (string) ($findings[0]['component']['version'] ?? '');
    foreach (feedReportedFixedVersions($findings) as $candidate) {
        if ($installed !== '' && version_compare($candidate, $installed, '<')) {
            continue;
        }
        $clearsAll = true;
        foreach ($findings as $finding) {
            if (rangeMatches($candidate, $finding['affected_versions'] ?? [])) {
                $clearsAll = false;
                break;
            }
        }
        if ($clearsAll) {
            return $candidate;
        }
    }
    return null;
}

function findingSummary(array $findings): array
{
    $categories = [
        'vulnerability' => 0,
        'integrity' => 0,
        'indicator' => 0,
        'observation' => 0,
        'configuration' => 0,
    ];
    $components = [];

    foreach ($findings as $finding) {
        $category = (string) ($finding['category'] ?? 'other');
        $categories[$category] = ($categories[$category] ?? 0) + 1;
        if ($category !== 'vulnerability' || !is_array($finding['component'] ?? null)) {
            continue;
        }

        $component = $finding['component'];
        $key = strtolower(
            (string) ($component['type'] ?? '') . ':' . (string) ($component['slug'] ?? '')
        );
        if (!isset($components[$key])) {
            $components[$key] = [
                'type' => (string) ($component['type'] ?? ''),
                'slug' => (string) ($component['slug'] ?? ''),
                'name' => (string) ($component['name'] ?? ''),
                'installed_version' => (string) ($component['version'] ?? ''),
                'advisories' => 0,
                'highest_severity' => 'low',
                'unpatched_advisories' => 0,
                'actionability' => 'monitor_unpatched_core',
                '_findings' => [],
            ];
        }
        $components[$key]['advisories']++;
        $components[$key]['_findings'][] = $finding;
        $severity = (string) ($finding['severity'] ?? 'low');
        if (
            severityValue($severity)
            > severityValue($components[$key]['highest_severity'])
        ) {
            $components[$key]['highest_severity'] = $severity;
        }
        if (!($finding['patch_available'] ?? false)) {
            $components[$key]['unpatched_advisories']++;
        }
        if (($finding['actionability'] ?? '') !== 'monitor_unpatched_core') {
            $components[$key]['actionability'] = 'action_required';
        }
    }

    foreach ($components as &$component) {
        $component['feed_reported_fixed_versions'] = feedReportedFixedVersions(
            $component['_findings']
        );
        $component['lowest_feed_reported_clear_version'] = lowestFeedReportedClearVersion(
            $component['_findings']
        );
        unset($component['_findings']);
    }
    unset($component);

    ksort($components, SORT_STRING);
    $actionableComponents = count(array_filter(
        $components,
        static fn (array $component): bool =>
            ($component['actionability'] ?? '') === 'action_required'
    ));
    return [
        'findings' => count($findings),
        'vulnerability_findings' => $categories['vulnerability'],
        'affected_components' => count($components),
        'actionable_components' => $actionableComponents,
        'advisory_components' => count($components) - $actionableComponents,
        'integrity_findings' => $categories['integrity'],
        'indicator_findings' => $categories['indicator'],
        'observations' => $categories['observation'],
        'configuration_findings' => $categories['configuration'],
        'components' => array_values($components),
    ];
}

function severityValue(string $severity): int
{
    return ['low' => 1, 'moderate' => 2, 'high' => 3, 'critical' => 4][$severity] ?? 0;
}

function componentAction(string $site, array $findings): array
{
    usort(
        $findings,
        static fn (array $left, array $right): int =>
            severityValue((string) ($right['severity'] ?? ''))
            <=> severityValue((string) ($left['severity'] ?? ''))
    );
    $component = $findings[0]['component'];
    $severity = (string) ($findings[0]['severity'] ?? 'moderate');
    $cves = array_values(array_unique(array_filter(array_map(
        static fn (array $finding): string => (string) ($finding['cve'] ?? ''),
        $findings
    ))));
    $fixedVersions = feedReportedFixedVersions($findings);
    $clearVersion = lowestFeedReportedClearVersion($findings);
    $triggering = [];
    foreach ($findings as $finding) {
        $findingSeverity = (string) ($finding['severity'] ?? '');
        if (
            $findingSeverity === 'critical'
            || (
                $findingSeverity === 'high'
                && stripos((string) ($finding['message'] ?? ''), 'unauthenticated') !== false
            )
        ) {
            $triggering[] = $finding;
        }
    }
    usort(
        $triggering,
        static fn (array $left, array $right): int =>
            severityValue((string) ($right['severity'] ?? ''))
            <=> severityValue((string) ($left['severity'] ?? ''))
    );
    $immediate = $triggering !== [];
    $headline = $immediate ? $triggering[0] : $findings[0];
    $name = (string) ($component['name'] ?? $component['slug'] ?? 'component');
    $recommended = [];
    if ($clearVersion !== null) {
        $recommended[] = "Test and deploy {$name} {$clearVersion}, the lowest feed-reported candidate outside all matched ranges, or a vendor-confirmed compatible backport.";
        $recommended[] = 'If compatibility blocks that version, disable the component or affected feature until a supported fix is available.';
    } else {
        $recommended[] = 'Wordfence does not report a fixed version; check the vendor advisory for a compatible fix or backport.';
        $recommended[] = 'Until resolved, disable the component or affected feature or apply a vendor-supported mitigation.';
    }
    if ($immediate) {
        $recommended[] = 'Review relevant users, authentication events, and application logs for signs of exploitation.';
    }

    return [
        'priority' => $severity,
        'site' => $site,
        'type' => 'vulnerable_component',
        'reason' => (string) ($headline['message'] ?? 'Known vulnerability'),
        'component' => [
            'type' => (string) ($component['type'] ?? ''),
            'slug' => (string) ($component['slug'] ?? ''),
            'name' => $name,
            'installed_version' => (string) ($component['version'] ?? ''),
        ],
        'advisory_count' => count($findings),
        'cves' => $cves,
        'feed_reported_fixed_versions' => $fixedVersions,
        'lowest_feed_reported_clear_version' => $clearVersion,
        'triggering_advisories' => array_map(
            static fn (array $finding): array => [
                'id' => (string) ($finding['id'] ?? ''),
                'cve' => (string) ($finding['cve'] ?? ''),
                'severity' => (string) ($finding['severity'] ?? ''),
                'message' => (string) ($finding['message'] ?? ''),
            ],
            $triggering
        ),
        'advisories' => array_map(
            static fn (array $finding): array => [
                'id' => (string) ($finding['id'] ?? ''),
                'cve' => (string) ($finding['cve'] ?? ''),
                'severity' => (string) ($finding['severity'] ?? ''),
                'message' => (string) ($finding['message'] ?? ''),
                'affected_versions' => $finding['affected_versions'] ?? [],
                'fixed_in' => $finding['fixed_in'] ?? [],
            ],
            $findings
        ),
        'recommended_actions' => $recommended,
        '_immediate' => $immediate,
    ];
}

function configurationAction(string $site, array $findings): array
{
    usort(
        $findings,
        static fn (array $left, array $right): int =>
            severityValue((string) ($right['severity'] ?? ''))
            <=> severityValue((string) ($left['severity'] ?? ''))
    );
    $fixes = array_values(array_unique(array_filter(array_map(
        static fn (array $finding): string => (string) ($finding['recommended_fix'] ?? ''),
        $findings
    ))));
    $primary = $findings[0];
    return [
        'priority' => $primary['severity'] ?? 'high',
        'site' => $site,
        'type' => 'configuration_risk',
        'reason' => (string) ($primary['message'] ?? 'Unsafe WordPress configuration')
            . (count($findings) > 1
                ? sprintf(' (+%d more configuration finding(s))', count($findings) - 1)
                : ''),
        'path' => $primary['path'] ?? '',
        'finding_count' => count($findings),
        'findings' => array_map(
            static fn (array $finding): array => [
                'id' => $finding['id'] ?? '',
                'severity' => $finding['severity'] ?? '',
                'message' => $finding['message'] ?? '',
                'path' => $finding['path'] ?? '',
                'mode' => $finding['mode'] ?? null,
                'recommended_fix' => $finding['recommended_fix'] ?? '',
            ],
            $findings
        ),
        'recommended_actions' => $fixes,
    ];
}

function reportActions(array $sites): array
{
    $result = [
        'immediate_actions' => [],
        'prompt_actions' => [],
        'advisories' => [],
        'observations' => [],
    ];
    foreach ($sites as $site) {
        $quiet = (bool) ($site['quiet'] ?? false);
        if (($site['errors'] ?? []) !== []) {
            $result['prompt_actions'][] = [
                'priority' => 'high',
                'site' => $site['site'] ?? 'unknown',
                'type' => 'incomplete_scan',
                'reason' => sprintf(
                    'Security scan coverage is incomplete due to %d error(s)',
                    count($site['errors'])
                ),
                'errors' => array_map(
                    static fn (array $error): array => [
                        'code' => (string) ($error['code'] ?? 'error'),
                        'message' => (string) ($error['message'] ?? ''),
                    ],
                    $site['errors']
                ),
                'recommended_actions' => [
                    'Resolve the reported access, limit, feed, or checksum problem and rerun the same scan mode.',
                    'Treat unscanned files or unavailable intelligence as unknown coverage, not as a clean result.',
                ],
            ];
        }
        $groups = [];
        $configurationGroups = ['immediate_actions' => [], 'prompt_actions' => []];
        foreach ($site['findings'] ?? [] as $finding) {
            $category = (string) ($finding['category'] ?? '');
            // A quiet site only counts when it shows signs of a break-in.
            if ($quiet && !in_array($category, ['indicator', 'integrity'], true)) {
                continue;
            }
            if ($category === 'vulnerability') {
                if (($finding['actionability'] ?? '') === 'monitor_unpatched_core') {
                    $result['advisories'][] = [
                        'site' => $site['site'],
                        'type' => 'unpatched_core_advisory',
                        'severity' => $finding['severity'] ?? 'moderate',
                        'cve' => $finding['cve'] ?? '',
                        'reason' => $finding['message'] ?? '',
                        'guidance' => 'No update is reported by Wordfence; monitor WordPress guidance and apply relevant mitigations.',
                    ];
                    continue;
                }
                $component = $finding['component'] ?? [];
                $key = strtolower(
                    (string) ($component['type'] ?? '')
                    . ':'
                    . (string) ($component['slug'] ?? '')
                );
                $groups[$key][] = $finding;
                continue;
            }
            if (
                $category === 'indicator'
                && ($finding['severity'] ?? '') === 'critical'
                && ($finding['confidence'] ?? '') === 'high'
            ) {
                $result['immediate_actions'][] = [
                    'priority' => 'critical',
                    'site' => $site['site'],
                    'type' => 'possible_compromise',
                    'reason' => $finding['message'] ?? 'High-confidence execution indicator',
                    'path' => $finding['path'] ?? '',
                    'recommended_actions' => [
                        'Restrict access to the affected site while preserving the file and relevant logs.',
                        'Compare the file with a trusted vendor copy and investigate how it was introduced.',
                        'If compromise is confirmed, rotate application, database, hosting, and administrator credentials from a trusted device.',
                    ],
                ];
            } elseif ($category === 'integrity') {
                $target = ($finding['severity'] ?? '') === 'critical'
                    ? 'immediate_actions'
                    : 'prompt_actions';
                $result[$target][] = [
                    'priority' => $finding['severity'] ?? 'high',
                    'site' => $site['site'],
                    'type' => 'integrity_review',
                    'reason' => $finding['message'] ?? 'File integrity issue',
                    'path' => $finding['path'] ?? '',
                    'recommended_actions' => [
                        'Compare the file with the official package before replacing or deleting it.',
                        'Preserve the current file and relevant logs if unauthorized modification is suspected.',
                    ],
                ];
            } elseif ($category === 'indicator') {
                $result['prompt_actions'][] = [
                    'priority' => $finding['severity'] ?? 'moderate',
                    'site' => $site['site'],
                    'type' => 'indicator_review',
                    'reason' => $finding['message'] ?? 'Local indicator needs review',
                    'sample_paths' => $finding['sample_paths'] ?? [],
                    'recommended_actions' => [
                        'Review the listed files and confirm whether they are expected and web-executable.',
                    ],
                ];
            } elseif ($category === 'configuration') {
                $target = ($finding['actionability'] ?? '') === 'immediate'
                    ? 'immediate_actions'
                    : 'prompt_actions';
                $configurationGroups[$target][] = $finding;
            } elseif ($category === 'observation') {
                $result['observations'][] = [
                    'site' => $site['site'],
                    'type' => (string) ($finding['id'] ?? 'observation'),
                    'reason' => $finding['message'] ?? '',
                    'count' => $finding['count'] ?? 0,
                    'sample_paths' => $finding['sample_paths'] ?? [],
                    'path' => $finding['path'] ?? '',
                    'guidance' => $finding['guidance'] ?? '',
                ];
            }
        }
        foreach ($groups as $group) {
            $action = componentAction((string) $site['site'], $group);
            $target = $action['_immediate'] ? 'immediate_actions' : 'prompt_actions';
            unset($action['_immediate']);
            $result[$target][] = $action;
        }
        foreach ($configurationGroups as $target => $group) {
            if ($group !== []) {
                $result[$target][] = configurationAction((string) $site['site'], $group);
            }
        }
    }
    usort(
        $result['immediate_actions'],
        static fn (array $left, array $right): int =>
            severityValue((string) ($right['priority'] ?? ''))
            <=> severityValue((string) ($left['priority'] ?? ''))
    );
    return $result;
}

function scanSite(
    string $domain,
    string $root,
    string $feedPath,
    string $mode,
    string $checksumCache,
    string $siteType = 'production',
    bool $quietNonlive = false
): array {
    // An unknown type counts as live, so a typing mistake never silences a site.
    $live = !in_array(strtolower(trim($siteType)), ['dev', 'staging', 'blueprint'], true);
    $quiet = $quietNonlive && !$live;
    $errors = [];
    if (!is_dir($root) || !is_readable($root)) {
        return [
            'site' => $domain,
            'doc_root' => $root,
            'site_type' => $siteType,
            'live' => $live,
            'verdict' => 'SCAN_INCOMPLETE',
            'scan_complete' => false,
            'inventory' => [],
            'findings' => [],
            'errors' => [[
                'code' => 'doc_root_unreadable',
                'message' => 'Registered document root is missing or unreadable',
            ]],
        ];
    }

    $components = inventory($root);
    if (($components[0]['version'] ?? '') === '') {
        $errors[] = [
            'code' => 'wordpress_version_unreadable',
            'message' => 'Could not determine the WordPress core version',
        ];
    }

    $findings = [];
    if ($feedPath === '-' || !is_file($feedPath)) {
        $errors[] = [
            'code' => 'vulnerability_feed_unavailable',
            'message' => 'No validated vulnerability feed was available',
        ];
    } else {
        $feed = readJson($feedPath);
        if (!validateFeed($feed)) {
            $errors[] = [
                'code' => 'vulnerability_feed_invalid',
                'message' => 'The vulnerability feed failed structural validation',
            ];
        } else {
            $findings = matchVulnerabilities($components, $feed);
        }
    }
    $findings = array_merge($findings, hardeningFindings($root));

    [$indicatorFindings, $indicatorErrors] = scanIndicators($root);
    $findings = array_merge($findings, $indicatorFindings);
    $errors = array_merge($errors, $indicatorErrors);

    if ($mode === 'full') {
        [$checksumFindings, $checksumErrors] = scanChecksums(
            $root,
            $components,
            $checksumCache
        );
        $findings = array_merge($findings, $checksumFindings);
        $errors = array_merge($errors, $checksumErrors);
    }

    return [
        'site' => $domain,
        'doc_root' => $root,
        'site_type' => $siteType,
        'live' => $live,
        'quiet' => $quiet,
        'verdict' => siteVerdict($findings, $errors, $quiet),
        'scan_complete' => $errors === [],
        'summary' => findingSummary($findings),
        'inventory' => $components,
        'findings' => $findings,
        'errors' => $errors,
    ];
}

function feedMetadata(string $status, int $modifiedEpoch, int $maxAgeHours): array
{
    return [
        'provider' => 'wordfence',
        'status' => $status,
        'fetched_at' => $modifiedEpoch > 0 ? gmdate('c', $modifiedEpoch) : null,
        'age_hours' => $modifiedEpoch > 0
            ? max(0, intdiv(time() - $modifiedEpoch, 3600))
            : null,
        'max_age_hours' => $maxAgeHours,
    ];
}

function buildReport(
    string $mode,
    string $feedStatus,
    string $siteDirectory,
    int $feedModifiedEpoch = 0,
    int $feedMaxAgeHours = 48
): array
{
    $sites = [];
    foreach (glob(rtrim($siteDirectory, '/') . '/*.json') ?: [] as $path) {
        $sites[] = readJson($path);
    }
    usort($sites, static fn (array $a, array $b): int => strcmp($a['site'], $b['site']));

    $verdicts = [
        'NO_INDICATORS' => 0,
        'ADVISORY' => 0,
        'REVIEW' => 0,
        'EXPOSED' => 0,
        'SUSPICIOUS' => 0,
        'LIKELY_COMPROMISED' => 0,
        'SCAN_INCOMPLETE' => 0,
    ];
    $findingCount = 0;
    $vulnerabilityCount = 0;
    $affectedComponentInstances = 0;
    $actionableComponentInstances = 0;
    $advisoryComponentInstances = 0;
    $integrityCount = 0;
    $indicatorCount = 0;
    $configurationCount = 0;
    $observationCount = 0;
    $allComplete = in_array($feedStatus, ['updated', 'cached', 'offline_fresh'], true);
    foreach ($sites as $site) {
        $verdict = $site['verdict'] ?? 'SCAN_INCOMPLETE';
        $verdicts[$verdict] = ($verdicts[$verdict] ?? 0) + 1;
        $findingCount += count($site['findings'] ?? []);
        $siteSummary = $site['summary'] ?? findingSummary($site['findings'] ?? []);
        $vulnerabilityCount += (int) ($siteSummary['vulnerability_findings'] ?? 0);
        $affectedComponentInstances += (int) ($siteSummary['affected_components'] ?? 0);
        $actionableComponentInstances += (int) ($siteSummary['actionable_components'] ?? 0);
        $advisoryComponentInstances += (int) ($siteSummary['advisory_components'] ?? 0);
        $integrityCount += (int) ($siteSummary['integrity_findings'] ?? 0);
        $indicatorCount += (int) ($siteSummary['indicator_findings'] ?? 0);
        $configurationCount += (int) ($siteSummary['configuration_findings'] ?? 0);
        $observationCount += (int) ($siteSummary['observations'] ?? 0);
        $allComplete = $allComplete && (bool) ($site['scan_complete'] ?? false);
    }

    $overall = match (true) {
        $verdicts['LIKELY_COMPROMISED'] > 0 => 'LIKELY_COMPROMISED',
        $verdicts['SUSPICIOUS'] > 0 => 'SUSPICIOUS',
        $verdicts['EXPOSED'] > 0 => 'EXPOSED',
        !$allComplete || $verdicts['SCAN_INCOMPLETE'] > 0 => 'SCAN_INCOMPLETE',
        $verdicts['REVIEW'] > 0 => 'REVIEW',
        $verdicts['ADVISORY'] > 0 => 'ADVISORY',
        default => 'NO_INDICATORS',
    };
    $actions = reportActions($sites);

    return [
        'timestamp' => gmdate('c'),
        'hostname' => gethostname() ?: 'unknown',
        'scanner' => ['name' => 'server-config-security-check', 'version' => 5],
        'mode' => $mode,
        'verdict' => $overall,
        'scan_complete' => $allComplete,
        'feed' => feedMetadata($feedStatus, $feedModifiedEpoch, $feedMaxAgeHours),
        'summary' => [
            'sites_scanned' => count($sites),
            'findings' => $findingCount,
            'vulnerability_findings' => $vulnerabilityCount,
            'affected_component_instances' => $affectedComponentInstances,
            'actionable_component_instances' => $actionableComponentInstances,
            'advisory_component_instances' => $advisoryComponentInstances,
            'integrity_findings' => $integrityCount,
            'indicator_findings' => $indicatorCount,
            'configuration_findings' => $configurationCount,
            'observations' => $observationCount,
            'immediate_actions' => count($actions['immediate_actions']),
            'prompt_actions' => count($actions['prompt_actions']),
            'verdicts' => $verdicts,
        ],
        'immediate_actions' => $actions['immediate_actions'],
        'prompt_actions' => $actions['prompt_actions'],
        'advisories' => $actions['advisories'],
        'observations' => $actions['observations'],
        'sites' => $sites,
    ];
}

function reportFingerprint(array $report): string
{
    $stable = [
        'verdict' => $report['verdict'] ?? '',
        'scan_complete' => $report['scan_complete'] ?? false,
        'feed_status' => $report['feed']['status'] ?? '',
        'sites' => [],
    ];
    foreach ($report['sites'] ?? [] as $site) {
        $findings = [];
        foreach ($site['findings'] ?? [] as $finding) {
            $component = is_array($finding['component'] ?? null)
                ? $finding['component']
                : [];
            $findings[] = [
                'id' => $finding['id'] ?? '',
                'category' => $finding['category'] ?? '',
                'severity' => $finding['severity'] ?? '',
                'actionability' => $finding['actionability'] ?? '',
                'message' => $finding['message'] ?? '',
                'path' => $finding['path'] ?? '',
                'mode' => $finding['mode'] ?? null,
                'count' => $finding['count'] ?? null,
                'details' => $finding['details'] ?? null,
                'component' => [
                    'type' => $component['type'] ?? '',
                    'slug' => $component['slug'] ?? '',
                    'version' => $component['version'] ?? '',
                ],
                'affected_versions' => $finding['affected_versions'] ?? [],
                'fixed_in' => $finding['fixed_in'] ?? [],
            ];
        }
        usort(
            $findings,
            static fn (array $left, array $right): int =>
                strcmp((string) json_encode($left), (string) json_encode($right))
        );
        $errors = $site['errors'] ?? [];
        usort(
            $errors,
            static fn (array $left, array $right): int =>
                strcmp((string) json_encode($left), (string) json_encode($right))
        );
        $stable['sites'][] = [
            'site' => $site['site'] ?? '',
            'verdict' => $site['verdict'] ?? '',
            'scan_complete' => $site['scan_complete'] ?? false,
            'findings' => $findings,
            'errors' => $errors,
        ];
    }
    return hash('sha256', (string) json_encode($stable));
}

function printSummaryLine(array $report): void
{
    $summary = $report['summary'];
    printf(
        "Security scan: %s | sites=%d findings=%d immediate=%d complete=%s feed=%s\n",
        $report['verdict'],
        $summary['sites_scanned'],
        $summary['findings'],
        $summary['immediate_actions'] ?? 0,
        $report['scan_complete'] ? 'yes' : 'no',
        $report['feed']['status']
    );
}

function printImmediateActions(array $actions): void
{
    if ($actions === []) {
        return;
    }
    printf("\nIMMEDIATE ACTIONS: %d\n", count($actions));
    foreach ($actions as $action) {
        $component = $action['component'] ?? null;
        $target = is_array($component)
            ? sprintf(
                '%s %s',
                (string) ($component['name'] ?? $component['slug'] ?? 'component'),
                (string) ($component['installed_version'] ?? '')
            )
            : (string) ($action['path'] ?? $action['type'] ?? 'security issue');
        printf(
            "\n[%s] %s — %s\n%s\n",
            strtoupper((string) ($action['priority'] ?? 'critical')),
            (string) ($action['site'] ?? 'unknown site'),
            trim($target),
            (string) ($action['reason'] ?? 'Immediate security action required')
        );
        if (array_key_exists('lowest_feed_reported_clear_version', $action)) {
            $fixed = $action['lowest_feed_reported_clear_version'];
            echo $fixed === null
                ? "Fixed version: not reported by Wordfence\n"
                : "Fixed in: {$fixed} (lowest feed-reported candidate clearing all matches)\n";
        }
        $recommended = $action['recommended_actions'][0] ?? '';
        if ($recommended !== '') {
            echo "Action: {$recommended}\n";
        }
    }
}

function printSummary(array $report): void
{
    printSummaryLine($report);
    printImmediateActions($report['immediate_actions'] ?? []);
    foreach ($report['sites'] as $site) {
        printf(
            "  %-35s %-20s findings=%d errors=%d\n",
            $site['site'],
            $site['verdict'],
            count($site['findings']),
            count($site['errors'])
        );
    }
}

function validateChecksumResponse(string $type, array $json): bool
{
    if ($type === 'core' && !isset($json['checksums'])) {
        return false;
    }
    if ($type === 'plugin' && !isset($json['files'])) {
        return false;
    }
    return expectedChecksums($json) !== [];
}

$command = $argv[1] ?? '';
switch ($command) {
    case 'validate-feed':
        if (!isset($argv[2])) {
            fail('validate-feed requires a path');
        }
        exit(validateFeedFile($argv[2]) ? 0 : 1);

    case 'filter-feed':
        if (!isset($argv[2], $argv[3])) {
            fail('filter-feed requires a feed and site manifest');
        }
        if (!validateFeedFile($argv[2])) {
            fail('Cannot filter an invalid vulnerability feed');
        }
        writeJson(filterFeedFileForSites($argv[2], $argv[3]));
        break;

    case 'inventory':
        if (!isset($argv[2])) {
            fail('inventory requires a document root');
        }
        writeJson(inventory($argv[2]));
        break;

    case 'checksum-requests':
        if (!isset($argv[2])) {
            fail('checksum-requests requires a document root');
        }
        [$version, $locale] = wordpressVersion($argv[2]);
        if ($version !== '') {
            printf(
                "core\t%s\thttps://api.wordpress.org/core/checksums/1.0/?version=%s&locale=%s\n",
                checksumCacheName('core', $locale, $version),
                rawurlencode($version),
                rawurlencode($locale)
            );
        }
        foreach (inventory($argv[2]) as $component) {
            if ($component['type'] !== 'plugin' || $component['version'] === '') {
                continue;
            }
            printf(
                "plugin\t%s\thttps://downloads.wordpress.org/plugin-checksums/%s/%s.json\n",
                checksumCacheName('plugin', $component['slug'], $component['version']),
                rawurlencode($component['slug']),
                rawurlencode($component['version'])
            );
        }
        break;

    case 'validate-checksum':
        if (!isset($argv[2], $argv[3])) {
            fail('validate-checksum requires type and path');
        }
        exit(validateChecksumResponse($argv[2], readJson($argv[3])) ? 0 : 1);

    case 'scan-site':
        if (!isset($argv[2], $argv[3], $argv[4], $argv[5], $argv[6])) {
            fail('scan-site requires domain, root, feed, mode, and checksum cache');
        }
        writeJson(scanSite(
            $argv[2],
            $argv[3],
            $argv[4],
            $argv[5],
            $argv[6],
            $argv[7] ?? 'production',
            ($argv[8] ?? '') === 'quiet-nonlive'
        ));
        break;

    case 'report':
        if (!isset($argv[2], $argv[3], $argv[4])) {
            fail('report requires mode, feed status, and site result directory');
        }
        writeJson(buildReport(
            $argv[2],
            $argv[3],
            $argv[4],
            (int) ($argv[5] ?? 0),
            (int) ($argv[6] ?? 48)
        ));
        break;

    case 'fingerprint':
        if (!isset($argv[2])) {
            fail('fingerprint requires a report');
        }
        echo reportFingerprint(readJson($argv[2])), "\n";
        break;

    case 'summary':
        if (!isset($argv[2])) {
            fail('summary requires a report');
        }
        printSummary(readJson($argv[2]));
        break;

    case 'summary-line':
        if (!isset($argv[2])) {
            fail('summary-line requires a report');
        }
        printSummaryLine(readJson($argv[2]));
        break;

    case 'immediate-actions':
        if (!isset($argv[2])) {
            fail('immediate-actions requires a report');
        }
        $report = readJson($argv[2]);
        printImmediateActions($report['immediate_actions'] ?? []);
        break;

    case 'exit-code':
        if (!isset($argv[2])) {
            fail('exit-code requires a report');
        }
        $report = readJson($argv[2]);
        if (in_array(($report['verdict'] ?? ''), ['NO_INDICATORS', 'ADVISORY'], true)) {
            exit(0);
        }
        if (($report['verdict'] ?? '') === 'SCAN_INCOMPLETE') {
            exit(2);
        }
        exit(1);

    default:
        fail('Unknown security-scan.php command');
}
