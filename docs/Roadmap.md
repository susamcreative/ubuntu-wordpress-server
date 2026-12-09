# Roadmap

Status: **proposed, 2026-12-09.** Nothing below is implemented yet. Four owner decisions are open (see Decisions). Dates and versions are as of 2026-12-09; re-check anything version-dependent before implementing it.

This file is the starting point for the next round of work on this repository: what is wrong, why it matters, what the current sources say, and the order to fix it in. Per-server notes (domains, incidents, open weaknesses of one machine) never go in this public repository; keep them in `ops/<server>/`, which is gitignored.

## Why this exists

A production server built from this repository was reviewed after a vulnerability scan. What the review established:

- Every site's PHP ran as the same user as nginx, and that user was a member of the admin account's group. The admin account owned the web roots, the nginx configuration, the backups, and the scripts root's cron runs, and had passwordless sudo. One exploited plugin on any site could therefore reach every other site, the backups, and root.
- An anonymous visitor had uploaded web shells (GIF files carrying PHP) through a form plugin's upload route. There was no evidence they ever ran, but nothing in the layout would have contained them.
- Old staging copies of WordPress sat inside production web roots, publicly reachable and invisible to the scanner.
- The scanner's vulnerability feed had been stale for months, because the setup steps never install its API token or its cron entry.
- A login-only site redirected after rendering, so each redirect carried the full page, and the FastCGI cache stored and served those redirects.

The setup guides and scripts in this repository still build servers that way. The fixes below address the class, not one server.

## Principles

1. **Current sources are the minimum.** The guides follow SpinupWP's *Hosting WordPress Yourself* and its nginx kit (now `spinupwp/wordpress-nginx`). Where those moved ahead, their current version is the floor.
2. **Go beyond the sources where they do not cover us.** The SpinupWP setup "does not provide security isolation between sites" and the guide says it does not recommend it when isolation is needed; this repository hosts many sites per server, so isolation follows the PHP manual and the multi-site pattern below. Post-quantum TLS follows the current Mozilla Server Side TLS guidelines (now community-maintained at tlsref.org).
3. **Every change ships with tests** (`tests/run.sh`) and, when it changes an existing server's layout, a migration runbook that starts with one site.
4. **Verify version claims at implementation time.** Several facts below move quickly (nginx security releases, certificate lifetimes, distribution packages).

## Findings

Each finding has the evidence in this repository, why it matters, and the direction of the fix. `S` is security, `P` performance, `C` clarity.

### Security

**S1. One PHP user for every site, shared with nginx.**
Evidence: a single pool (`nginx/global/php-pool.conf:5`), nginx as `www-data` (`nginx/nginx.conf:1`), site files `_user_:www-data` with `wp-content` group-writable (`docs/Wordpress.md:128-137`, `apps/lib/rebind.sh:142-144`, repeated in `docs/Add Another Site.md`).
Why: any site's PHP can read every `wp-config.php` and rewrite every site's code, uploads, page cache and logs. The PHP manual: pools "are not a security mechanism, because they do not provide full separation; e.g. all pools would use a single OPcache instance".
Direction: one Unix user and one PHP-FPM pool per site; nginx keeps its own user and only reads; files owned by the site user; `php_admin_value open_basedir` as an extra net only (the manual calls it "in no way comprehensive"); OPcache `opcache.validate_permission=1` and `opcache.validate_root=1` because pools share one OPcache.

**S2. The admin account owns everything and has passwordless sudo.**
Evidence: `NOPASSWD: ALL` (`docs/Initial Setup.md:103`); sites, logs, cache, backups and scripts under the admin's home (`Initial Setup.md:313-317`); `www-data` added to the admin's group (`docs/Install LEMP.md:181`); `www` made group-writable with a wrong rationale (`Initial Setup.md:354-357`: nginx needs to traverse the folder, not write it); no umask set, and Ubuntu's private-group default gives the admin umask 002, so everything the admin creates is group-writable.
Why: with `www-data` in the admin's group, a site's PHP could write the admin's shell start-up files (zsh completion cache, `.selected_editor`), pm2's process list, and the folder of scripts that root's cron runs; passwordless sudo turns any admin foothold into root.
Direction: move sites to `/var/www/<site>`, logs to `/var/log/nginx`, cache to `/var/cache/nginx`, backups to a root-only folder, scripts to a root-owned location; never share the admin's group; decide on sudo with a password (Decision 4); set a deliberate umask.

**S3. The admin user owns `/etc/nginx`.**
Evidence: `sudo chown -R _user_ /etc/nginx/` (`docs/Install LEMP.md:131`). Scripts disagree on how they write there: `apps/create-site.sh` uses `sudo`, `apps/setup-staging-nginx.sh` writes directly.
Why: whoever can change nginx configuration gets root at the next reload (the master process opens log files as root, so an `access_log` pointed at a file root executes is enough). With S2's umask, new files there were writable by every site.
Direction: root-owned `/etc/nginx`; every script and `apps/deploy.sh` write through `sudo` consistently.

**S4. nginx can include files that sites can write.**
Evidence: security plugins (Hide My WP, Solid Security) generate nginx rule files inside the web root and ask for an `include` of them; `apps/create-site.sh` clones a blueprint's vhost with `sed`, carrying such includes into new sites.
Why: the plugin (running as the site's PHP user) can rewrite a file nginx loads as root.
Direction: plugin rules are reviewed and copied into `/etc/nginx` by the admin; a test fails on any `include` that points into a web root or `/home`.

**S5. Staging copies are expected inside production web roots, without a login.**
Evidence: `apps/setup-staging-nginx.sh:60` looks for staging at `<site>/staging` and `<site>/wp-content/staging`; staging vhosts are built from `template_no_caching.conf` with only `X-Robots-Tag`.
Why: the copy is reachable under the production domain as well as the staging hostname, runs old plugin versions, and is invisible to the scanner.
Direction: staging lives outside production roots and behind a login; production vhosts refuse `/staging`; the scanner discovers every WordPress install under the web roots (S7).

**S6. Backups.**
Evidence: `apps/backup.sh:69,82` creates archives without a restrictive umask (they come out world-readable); backups stay on the server; the server configuration (nginx, PHP, database settings, crontabs, the registry) is not backed up; restores are never tested.
Why: a compromised or lost server takes its backups with it; readable archives hand every site's database to any process.
Direction: `umask 077` and a root-only backup folder; encrypted off-site copies; a configuration backup; a scheduled test restore (SpinupWP's maintenance chapter recommends periodic test restores).

**S7. The scanner is not installed by the setup flow.**
Evidence: `docs/Security Monitoring.md` documents the token and cron, but the build steps never reach them; nothing alarms when the feed goes stale; scans cover registered `DOC_ROOT`s only.
Direction: install token and cron as part of setup; `health-check.sh` alerts when the feed is older than its maximum age; discover every `wp-config.php` under the web roots; run full mode nightly.

**S8. TLS configuration is dated** (`nginx/global/server/ssl.conf`).
- `:26-29` OCSP stapling and its resolver do nothing: Let's Encrypt dropped OCSP URLs from certificates on 2025-05-07 and shut the responders down on 2025-08-06. SpinupWP now says it "can no longer recommend" stapling.
- `:31` `ssl_dhparam` is unused with ECDHE-only ciphers; both guides still generate it (`docs/Install LEMP.md:107`, `docs/SSL Let's Encrypt.md:31`).
- `:8` `EECDH+CHACHA20:EECDH+AES` still admits CBC and SHA-1 suites; upstream now uses the six AEAD suites of Mozilla Intermediate.
- `:9` lists `secp521r1` (dropped upstream for OpenSSL 3.0 compatibility) and no post-quantum group.
- `:22` HSTS is one year; current Mozilla guidance is two years (`max-age=63072000`).
- Session tickets are left at nginx's default rather than chosen.

**S9. SSH and OS hardening are missing from the setup guide.**
Evidence (`docs/Initial Setup.md`): no step sets `PermitRootLogin no` or `PasswordAuthentication no`, or checks `/etc/ssh/sshd_config.d/` for overrides (SpinupWP chapter 1 does all three); `service sshd restart` (`:83`) does not apply a port change on Ubuntu 24.04, where SSH is socket-activated (`systemctl daemon-reload` and a restart of `ssh.socket` are needed); fail2ban is installed without jails (`:247-251`) and its default SSH jail watches port 22, not a custom port; port 22 stays open after SSH moves (`:152` says to block it, no step does); no unattended-upgrades or reboot policy; no UTC time.

**S10. Database administration.**
Evidence: root keeps a password passed in `MYSQL_ROOT_PASS` (`docs/Install LEMP.md:66-81`), where SpinupWP keeps socket authentication for root and enables strong password validation; MariaDB is installed by piping a downloaded script into a root shell (`:52`); a new site's database password is passed as a `mysql -e` argument (`apps/create-site.sh:156`), visible in the process list while it runs (the helpers in `apps/lib/common.sh` already avoid this with `--defaults-extra-file=<(...)`).
Direction: socket-authenticated root through `sudo mysql`; packages from a signed repository or the distribution; SQL with secrets sent on stdin.

**S11. One object cache for all sites, with no access control.**
Evidence: `apt install redis-server` with no configuration (`docs/Install LEMP.md:202`).
Why: any site can read and overwrite another site's cached objects.
Direction: Valkey or Redis ACLs, one user per site restricted to that site's key prefix (`~prefix:*`), with `WP_REDIS_PREFIX` set per site; a memory cap and an eviction policy.

**S12. WordPress hardening gaps.**
- No `DISALLOW_FILE_EDIT`.
- `WP_CACHE_KEY_SALT` is generated on a third-party website (`docs/Wordpress.md:163`); generate secrets locally (`openssl rand -hex 32`).
- `xmlrpc.php` is open on every site; brute force through it ran to tens of thousands of attempts a fortnight on a reviewed server. Block it by default, opt in per site (Jetpack needs it).
- No rate limit on `wp-login.php`.
- WordPress is downloaded without verifying a checksum.
- The CSP (`nginx/global/server/security.conf:20`) allows inline and eval scripts from any https origin, so it protects little; upstream ships its CSP commented out and the guide uses a baseline that sets no script policy. Decide: a baseline without script rules, or a real policy rolled out in Report-Only first.

**S13. The page cache can serve private or per-visitor responses.**
- `fastcgi_cache_valid 60m;` (`nginx/sites-available/template.conf:62`) caches 302 redirects as well as pages; upstream uses `200 301 60m`.
- `fastcgi_ignore_headers Cache-Control Expires Set-Cookie;` (`nginx/global/server/fastcgi-cache.conf:9`) makes responses that set cookies cacheable, so a cookie set for one anonymous visitor can be replayed to others; the skip rules only look at cookies the visitor sends. Upstream has the same line, so this is a decision: keep it with a `fastcgi_hide_header Set-Cookie` policy for cached pages, or drop `Set-Cookie` from the ignore list and accept fewer cached pages on shops.
- The skip pattern `wp-.*.php` (`:27`) was corrected upstream to `/wp-.*.php`.

**S14. Smaller security items.**
- `apps/deploy.sh:23,26` copies with `rsync --no-perms`, so deployed files take the server user's umask (group-writable under S2).
- Dev and blueprint sites are public, with no login.
- No Cloudflare real-IP configuration in the repository, and no option to accept web traffic only from Cloudflare's ranges (plus Authenticated Origin Pulls).
- FastCGI parameters lack `fastcgi_param HTTP_PROXY "";` (httpoxy); cheap to add.
- `nginx/sites-available/default:1` says it returns 444; it returns 404 (`:7`).

### Post-quantum

| Connection | Today | What it takes |
|---|---|---|
| Visitor to Cloudflare | Hybrid ML-KEM (`X25519MLKEM768`), Cloudflare's default | Nothing |
| Cloudflare to the server | Classical `X25519` | OpenSSL 3.5 or later on the server and a group list that includes `X25519MLKEM768`. Cloudflare's automatic key exchange to origins prefers it once the origin offers it. |
| SSH | Hybrid `sntrup761x25519` (OpenSSH 9.6 on 24.04) | Ubuntu 26.04 ships OpenSSH 10.2, default `mlkem768x25519` |
| Certificates | Classical | Nothing yet: no public CA issues post-quantum certificates; Let's Encrypt plans Merkle Tree Certificates (production targeted for 2027) |
| Backups at rest | Unencrypted, on the server | Encrypt off-site copies; symmetric encryption is already quantum-safe |

- Ubuntu 24.04 ships OpenSSL 3.0.13, which has no ML-KEM, and Ubuntu does not plan to backport it. Ubuntu 26.04 ships OpenSSL 3.5.5. nginx.org packages build against the distribution's OpenSSL, so the server's OS decides.
- `ssl_ecdh_curve` with an explicit list overrides OpenSSL's default; our list contains no post-quantum group, so it would keep the connection classical even on OpenSSL 3.5. Mozilla guidelines 5.8 recommend `X25519MLKEM768:X25519:prime256v1:secp384r1`.
- On OpenSSL 3.0 a post-quantum name in that directive can stop nginx from starting: the change ships with the move to 26.04, or the template detects the OpenSSL version.
- Cloudflare's "post-quantum compliance" requirement must stay off until the origin supports it (otherwise 525 errors).

### Versions

| Component | The docs say | Current | Notes |
|---|---|---|---|
| Ubuntu | 24.04 LTS | 26.04 LTS, released 2026-04-23; upgrades from 24.04 offered since 2026-09-29; 24.04 supported to May 2029 | 26.04: OpenSSL 3.5.5, PHP 8.5, MariaDB 11.8.6, MySQL 8.4, Valkey 9.0, OpenSSH 10.2, certbot 4.0.0, kernel 7.0. Upgrade notes: MySQL 8.4 locks `mysql_native_password` accounts by default; systemd drops cgroup v1. |
| nginx | mainline "1.29+" | stable 1.30.9 and mainline 1.31.11 (2026-12-09, six CVEs); 1.29 is retired | nginx.org packages cover 22.04, 24.04 and 26.04 |
| PHP | 8.5 from `ppa:ondrej/php` | 8.6.0 (2026-11-19); 8.5 security support to 2029-12-31; 8.3 security-only to 2027-12-31 | The PPA is frozen ("no longer receives updates"); packages moved to packages.sury.org, and 26.04 ships 8.5 itself. PHP 8.5 builds OPcache in. |
| Database | MariaDB 10.11 (vendor script) | MariaDB LTS 11.4, 11.8, 12.3 (10.11 ends 2028-02-16); MySQL 8.4 LTS | SpinupWP now uses MySQL 8.4. Decision 2. |
| Object cache | `redis-server` | Valkey 9 (the guide's choice); Redis 8 (adds an AGPL option) | Decision 3 |
| Certificates | certbot from APT; "renew every 60 days" | Let's Encrypt: 64-day certificates by default from 2027-02-10, 45-day from 2028-02-16; OCSP ended | Renewal information (ARI) needs certbot 4.1 or later; 26.04's package is 4.0.0 |
| WordPress | none stated | 7.2 (2026-12-08); recommends PHP 8.3+, MariaDB 10.11+ or MySQL 8.4+ | |

### Performance

- **P1. PHP-FPM and OPcache are untuned.** No `pm` sizing, OPcache memory or file limits, realpath cache or memory limit (`docs/Install LEMP.md:31-35`). Per-site pools (S1) allow `pm = ondemand` for quiet sites. Remove `php-dev`, `imap` and `xmlrpc` from the package list; add `intl` (`:21-25`).
- **P2. WP-Cron runs on visitors' page loads.** SpinupWP sets `DISABLE_WP_CRON` and runs cron from the system, per site, staggered.
- **P3. Page cache settings.** Add `fastcgi_cache_lock on`, `fastcgi_cache_background_update on` and `http_503` to `fastcgi_cache_use_stale` (upstream has the last two); cache only 200 and 301; set `max_size`; `keys_zone=...:100m` per site is far more than needed (1 MB holds about 8,000 keys).
- **P4. nginx.** `worker_connections 1024` (`nginx/nginx.conf:6`; upstream uses 8000 with `worker_rlimit_nofile 8192`), and the guide's formula (`docs/Install LEMP.md:155`: cores times `ulimit -n`) is wrong. Add `reset_timedout_connection on`. Add a log format with `$request_time`, `$upstream_response_time` and `$upstream_cache_status` so performance can be measured. Drop `gzip_disable "msie6"`. The MIME table (`nginx/global/mime-types.conf`) lacks `woff2`, `avif`, `mjs`, `wasm` and `webmanifest`; with `nosniff`, AVIF served as generic binary can fail to display. Prefer nginx's maintained `mime.types`.
- **P5. MariaDB and the object cache are untuned.** No buffer pool sizing; no cache memory cap or eviction policy.
- **P6. Upload limits disagree.** nginx 128 MB (`nginx/global/limits.conf:17`), PHP 512 MB (`docs/Install LEMP.md:33-34`); upstream uses 64 MB.
- **P7. Deliberately not adopted: HTTP/3 and brotli at the origin.** Upstream added both. Behind Cloudflare, visitors already get HTTP/3 and brotli from the edge, and the Cloudflare-to-origin connection does not use them. Revisit only for sites served without Cloudflare.

### Clarity

- **C1. Server and repository drift, and nothing detects it.** A reviewed server ran scripts that are not in the repository, lacked scripts that are, and carried configuration (Cloudflare real IP, catch-all server) found only on the server. Add a drift check that compares deployed files with the repository by hash.
- **C2. Dated or dead sources.** DigitalOcean tutorials for Ubuntu 16.04 and 20.04; the old WordPress Codex nginx page (now developer.wordpress.org); securityheaders.io (now .com); `deliciousbrains/wordpress-nginx` (moved to `spinupwp/wordpress-nginx`, default branch `develop`); randomkeygen.com; the old oh-my-zsh URL.
- **C3. Statements that are wrong.** The `775` rationale; the `worker_connections` formula; "renew every 60 days" (certbot renews 30 days before expiry, and lifetimes are shortening); "nginx automatically reloads after renewal" (only for certificates issued with the nginx plugin; DNS-01 certificates need a deploy hook); the catch-all comment (444 against a 404); "set the webhook URL in the script" (it lives in `server.conf`); the WordPress upgrade section flips ownership of the whole site, contradicting the permission model; `dhparam` is generated twice; the `fastcgi_params` step edits a file the templates do not use; `service sshd restart`.
- **C4. Hand-replaced placeholders.** `_user_`, `_domain_name_` and others are replaced by hand across ten documents, while the scripts already read `apps/server.conf`.

## Phases

Each phase lands on its own branch, passes `tests/run.sh`, and is reviewed before merging. Existing servers follow a runbook; their owner applies it.

**Phase 1: isolation** (S1 to S5, S11, S14 deploy permissions)
New layout under `/var/www`, per-site users and pools, root-owned `/etc/nginx` written through `sudo`, an include guard, staging outside web roots, per-site object-cache users, explicit modes in `deploy.sh`.
Done when: on a test server built from the guides, a site's PHP user cannot write anything outside its own site and cache, cannot read another site's `wp-config.php`, cannot write `/etc/nginx` or the scripts root runs, and cannot read backups; the tests assert each of these; a migration runbook has moved one existing site.

**Phase 2: TLS and OS baseline** (S8, S9, Post-quantum, Versions)
Target Ubuntu 26.04 for new servers (Decision 1); `ssl.conf` to the Mozilla 5.8 profile with the post-quantum group; remove stapling and `dhparam`; SSH hardening, fail2ban jails, unattended upgrades with a reboot policy; certbot ready for shorter lifetimes (ARI or a lifetime-based renewal threshold) and a deploy hook for DNS-01 certificates; an upgrade runbook for 24.04 servers.
Done when: a 26.04 test server negotiates `X25519MLKEM768` with an OpenSSL 3.5 client, SSL Labs grades it A+, and `sshd -T` shows the hardened settings.

**Phase 3: data safety** (S6, S7, S10)
Backups with `umask 077` in a root-only folder, encrypted off-site copies, configuration backup, a scheduled test restore; the scanner installed by the setup flow with a staleness alarm and discovery of every install; database administration through socket authentication.
Done when: a test restore from the off-site copy succeeds unattended, and the health check alerts on a stale feed.

**Phase 4: performance** (P1 to P6)
Measure first (the log format in P4), then size PHP-FPM, OPcache, MariaDB and the object cache; system cron for WordPress; page-cache settings.
Done when: the log format is in place and the tuning values in the guides are derived from measured numbers, with the method written down.

**Phase 5: clarity** (C1 to C4, and the documentation side of S12 and S13)
Current sources, corrected statements, a drift check, settings from `server.conf` instead of hand-replaced placeholders.
Done when: every source link resolves to a current page, and the drift check runs in `health-check.sh`.

## Decisions

1. **Ubuntu 26.04 for new servers**, and plan existing servers' upgrades? Post-quantum on the Cloudflare-to-origin leg needs it.
2. **Database:** MariaDB 11.8 (what Ubuntu 26.04 ships) or MySQL 8.4 (what SpinupWP moved to)?
3. **Object cache:** Valkey or Redis 8?
4. **Admin sudo:** keep `NOPASSWD`? After Phase 1 no website can reach the admin account, but a stolen SSH key would still be one step from root.

## Research to do

Verify at implementation time; these were unverified or fast-moving on 2026-12-09.

- Mozilla 5.8's exact nginx settings for session tickets, session timeout and OCSP (5.7 still listed stapling).
- Whether nginx.org packages for 26.04 link OpenSSL 3.5 (expected, since they use the distribution's) and negotiate `X25519MLKEM768` with no further settings.
- certbot on 26.04: version 4.0.0 lacks ARI (added in 4.1.0). Choose between the snap package, a pip install, or a renewal threshold tied to lifetime.
- The Redis Object Cache plugin with Valkey and ACL users; whether its selective flush respects the prefix.
- PHP 8.6 compatibility of common plugins before moving past 8.5 (8.6 makes sessions stricter by default).
- MariaDB 12.3 changes `innodb_snapshot_isolation` to on; test before choosing it.
- The CSP direction in S12 (baseline without script rules, or a real policy in Report-Only first).
- How the pools' shared OPcache behaves with `opcache.validate_permission` and `opcache.validate_root` under per-site users.

## Sources

- SpinupWP, Hosting WordPress Yourself (chapters 0 to 10, 2025 edition): https://spinupwp.com/install-wordpress-ubuntu/
- SpinupWP nginx kit (moved from deliciousbrains/wordpress-nginx): https://github.com/spinupwp/wordpress-nginx
- PHP-FPM configuration (pools are not a security mechanism): https://www.php.net/manual/en/install.fpm.configuration.php
- PHP supported versions: https://www.php.net/supported-versions.php
- Frozen PHP PPA and its replacement: https://launchpad.net/~ondrej/+archive/ubuntu/php
- nginx news and security releases: https://nginx.org/ ; packages: https://nginx.org/en/linux_packages.html
- nginx and post-quantum: https://blog.nginx.org/blog/pqc-nginx
- OpenSSL 3.5 (ML-KEM, LTS to 2030-04-08): https://openssl-library.org/news/openssl-3.5-notes
- Ubuntu and post-quantum: https://discourse.ubuntu.com/t/post-quantum-support-in-the-upcoming-26-04-lts/76840
- Ubuntu 26.04 release notes: https://documentation.ubuntu.com/release-notes/26.04/
- Mozilla Server Side TLS (community-maintained): https://docs.tlsref.org/server-side-tls.html
- Cloudflare post-quantum to origins: https://developers.cloudflare.com/ssl/post-quantum-cryptography/pqc-to-origin/
- Let's Encrypt ending OCSP: https://letsencrypt.org/2024/12/05/ending-ocsp.html
- Let's Encrypt shorter lifetimes: https://letsencrypt.org/2025/12/02/from-90-to-45
- OpenSSH post-quantum: https://www.openssh.org/pq.html
- WordPress requirements: https://wordpress.org/about/requirements/ ; hosting handbook: https://make.wordpress.org/hosting/handbook/server-environment/
- Valkey ACLs: https://valkey.io/topics/acl/
