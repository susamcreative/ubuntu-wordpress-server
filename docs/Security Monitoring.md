# Security Monitoring

`~/apps/security-check.sh` is a read-only, cron-safe WordPress security
scanner. It starts, updates its cached intelligence when due, scans registered
sites, writes a report, optionally sends a webhook, and exits. It is not a
daemon and never deletes, quarantines, repairs, or updates site files.

It uses each registry record's `DOC_ROOT`; it does not guess paths and it does
not load WordPress or execute plugin/theme PHP.

The scanner is intentionally not self-modifying. It refreshes and validates
its cached Wordfence intelligence automatically when due, while scanner code
is updated through this repository's normal deployment process.

## Requirements

- PHP CLI (already installed by this server guide)
- `curl`
- No WP-CLI dependency

## Get the free Wordfence API token

The Wordfence Intelligence v3 vulnerability API remains free, but since March
9, 2026 it requires a separate API authorization token.

1. Sign in to or create a free account at
   [wordfence.com](https://www.wordfence.com/sign-in/).
2. Open the Wordfence account dashboard.
3. Open **Integrations**.
4. Generate an API token for the vulnerability data feed.

A free Wordfence **plugin license key is not the API token**. The API token is
used as a Bearer token. Wordfence documents a default rate limit of one feed
request per 30 minutes; this scanner downloads at most once every 24 hours by
default and reuses the validated cache for intervening scans.

Configure instance state on the server:

```bash
nano ~/apps/server.conf
```

```bash
WORDFENCE_API_TOKEN="paste-the-integrations-api-token"
SECURITY_WEBHOOK_URL="" # empty reuses WEBHOOK_URL
```

Protect the configuration because it contains credentials:

```bash
chmod 600 ~/apps/server.conf
```

Never commit `server.conf`; it is already ignored by this repository.

## First server test

Test authentication and cache the feed:

```bash
~/apps/security-check.sh --update-only
```

If Wordfence returns 401, confirm that the value came from **Account →
Integrations**, not the free plugin license screen.

Run one site's fast scan:

```bash
~/apps/security-check.sh --site example.com --quick
```

Run its complete integrity scan:

```bash
~/apps/security-check.sh --site example.com --full
```

Then scan all registered sites:

```bash
~/apps/security-check.sh --quick
~/apps/security-check.sh --full
```

Quick mode checks installed versions against current vulnerability
intelligence, searches for high-confidence local PHP indicators, and checks
focused local hardening failures such as world-writable WordPress configuration
or PHP code. Full mode also downloads official WordPress.org checksums and
verifies WordPress core and repository-hosted plugins. Premium and custom
plugins generally have no public checksums; their absence is recorded without
pretending they were verified.

WordPress.org may record more than one accepted hash for a file. When an author
amends a release after publication without changing the version, the original
hash stays and the amended one is added. Every recorded hash is accepted, and
`sha256` is preferred over `md5` when both are present, so an amended release is
not reported as tampered with.

### Live and non-live sites

The registry `TYPE` decides whether a site is live: `production` is live, while
`dev`, `staging` and `blueprint` are non-live. On a non-live site, vulnerability,
configuration and observation findings remain in the site report for reference
but create no actions and do not change the site or overall verdict. Compromise
evidence is still reported and acted on, so a non-live site is ignored until it
shows integrity or indicator findings. Scan coverage errors still make the scan
incomplete.

### Vulnerability source and version matching

This implementation uses **Wordfence Intelligence as its only vulnerability
feed**. WordPress.org is used only for file-integrity checksums; it is not a
second vulnerability provider.

The scanner does not recommend general updates and does not treat an old
version as vulnerable merely because a newer version exists. A vulnerability
finding is created only when all three values match the Wordfence record:

1. component type;
2. component slug;
3. installed version inside one of the feed's `affected_versions` ranges.

For example, a vulnerability whose affected range is exactly `6.9.1` does not
match installed version `6.9.0`. Each JSON finding retains the exact
`affected_versions`, `patch_status`, `fixed_in`, and `patched_versions` values
used for the decision so locked-version sites can be audited without assuming
that every component must be upgraded.

`patched_versions` are known safe release boundaries from the feed, not an
instruction to update to the newest release. If a locked component is in an
affected range but cannot be updated compatibly, the remaining choices are to
disable it, apply a vendor-supported backport, mitigate the vulnerable feature,
or accept and document the exposure.

When several advisories affect the same component, the report calculates
`lowest_feed_reported_clear_version`: the first version among Wordfence's
reported fixes that falls outside every matched affected range. For example,
if one issue is fixed in `2.0.0.5` but another still affects releases through
`2.0.0.6`, the combined action reports `2.0.0.7`, not `2.0.0.5` and not the
latest available release. Compatibility still has to be tested.

`patch_status: not_reported_by_wordfence` means exactly that. It does not claim
that the vendor has no private fix, backport, or newer release.

`version_match_confidence: high` means the installed type, slug, and version
matched the feed. It does not mean exploitation was observed. Vulnerability
findings therefore also state:

```json
"applicability": "not_assessed",
"exploitation_detected": false
```

## Results

Each site and the overall report receive one verdict:

| Verdict | Meaning |
| --- | --- |
| `NO_INDICATORS` | scan completed and found no configured indicators |
| `ADVISORY` | only non-actionable global core advisories or defense-in-depth observations were found |
| `REVIEW` | a low-confidence or context-dependent local finding needs review |
| `EXPOSED` | a known-vulnerable component version is installed |
| `SUSPICIOUS` | local files or integrity checks need investigation |
| `LIKELY_COMPROMISED` | a high-confidence malicious execution pattern was found |
| `SCAN_INCOMPLETE` | intelligence, files, or a required check were unavailable |

`NO_INDICATORS` is intentionally not called “clean”: a periodic scanner cannot
prove the absence of compromise.

Reports are written to:

```text
~/logs/security-check.log
~/logs/security-reports/latest.json
~/logs/security-reports/<UTC-timestamp>.json
```

Exit codes are `0` for `NO_INDICATORS` or advisory-only results, `1` when
findings require review or action, and `2` when the scan is incomplete.

### Action-first reports

The JSON report places four derived lists before the detailed site findings:

- `immediate_actions`: high-confidence compromise evidence, critical
  configuration failures, critical vulnerabilities, and high unauthenticated
  vulnerabilities;
- `prompt_actions`: actionable lower-severity vulnerabilities, integrity
  changes, review items, and incomplete-scan coverage errors;
- `advisories`: global unpatched WordPress core records that cannot be cleared
  by updating;
- `observations`: defense-in-depth notes and values that could not be assessed
  safely without executing site configuration.

Multiple vulnerability records for one component are grouped into one action.
Each component action includes the installed version, every matched affected
range, feed-reported fixes, the lowest reported version that clears all
matches when one can be proven, and compatible alternatives such as disabling
the component or obtaining a vendor backport.

Immediate actions are printed to the terminal even with `--quiet`, and the same
arrays are included in webhook payloads. This keeps urgent remediation visible
without searching through the complete JSON.

### Focused hardening checks

Quick and full scans also report:

- world-writable `wp-config.php`;
- `wp-config.php` readable by users outside its owner/group;
- world-writable PHP files and directories containing PHP;
- world-writable WordPress code or uploads directories;
- weak, missing, duplicated, placeholder, or dynamically unassessed
  authentication keys and salts;
- dangerous WordPress debug, repair, and upload constants;
- empty or over-privileged literal database credentials without disclosing
  their values;
- likely configuration, database, archive, or Git artifacts in the public
  document root;
- recognizable password/private-key files in the public document root;
- non-empty public WordPress/PHP error logs.

The scanner parses `wp-config.php` without executing it and never includes
credential or salt values in reports. Dynamically supplied salts are reported
as not assessed, rather than mislabeled as weak. The dashboard file editor not
being explicitly disabled is a defense-in-depth observation only.

These are configuration risks, not proof of exploitation. Critical permission
failures appear in `immediate_actions` with a corrective permission
recommendation.

PHP files in WordPress uploads are handled by one generic storage rule; there
are no plugin- or vendor-name exemptions. Comment-only `index.php`
placeholders are ignored, and other PHP-like files are aggregated for
`REVIEW`. Archived code in uploads is not described as execution evidence.
The managed Nginx configuration separately denies PHP execution under uploads.
Unreadable paths outside generic inactive/upload storage remain explicit
coverage errors.

Documentation-only checksum changes such as `license.txt`, `readme.txt`, and
changelogs are ignored. PHP, JavaScript, CSS, and other package files remain
covered, and a full scan reports unexpected PHP or JavaScript files absent
from an available official plugin checksum manifest.

## Cron

Run quick scans every six hours and a full scan nightly:

```cron
15 */6 * * * /home/USER/apps/security-check.sh --quick --quiet >> /home/USER/logs/security-cron.log 2>&1
30 3 * * * /home/USER/apps/security-check.sh --full --quiet >> /home/USER/logs/security-cron.log 2>&1
```

Replace `USER` with the application user. Scans use a lock, so overlapping cron
runs fail safely instead of competing for resources.

## Cached-data safety

The vulnerability response is downloaded to a temporary file, structurally
validated, and only then atomically replaces the last-known-good cache. A
failed download never destroys valid cached intelligence. A stale or missing
feed produces `SCAN_INCOMPLETE` instead of a false healthy result.

The large Wordfence feed is streamed and filtered once per run to the
components actually installed on this server. It is not loaded separately for
every site.

Reports include the feed's `fetched_at`, `age_hours`, and configured
`max_age_hours`, so `status: cached` never hides how old the intelligence is.

Use cached intelligence without network access:

```bash
~/apps/security-check.sh --offline --quick
```

Force a webhook even if the report fingerprint is unchanged:

```bash
~/apps/security-check.sh --quick --force
```

Webhook payloads are the same JSON documents saved in
`security-reports/`. Repeated identical results are throttled.

## Incident handling

Do not delete or repair a suspicious file before preserving evidence. If the
scanner reports `LIKELY_COMPROMISED`, take the site out of service if
appropriate, preserve the report and relevant logs, take a forensic copy, and
rotate WordPress administrator, database, hosting, and SSH credentials from a
trusted device.
