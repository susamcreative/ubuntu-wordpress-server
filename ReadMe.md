# Ubuntu WordPress Server

Production-ready WordPress hosting on Ubuntu 24.04 LTS with Nginx, PHP 8.5, MariaDB 10.11, and Redis.

This repository provides optimized configurations for nginx (with SSL/TLS), oh-my-zsh terminal customization, and automated backup scripts for WordPress.

The documentation is platform-agnostic and works with any VPS provider (Hetzner, DigitalOcean, Vultr, AWS, etc.).

The documentation has two layers: a **setup tutorial** that builds the server (follow in order, once), and an **operator reference** for the registry-based management system that runs on it.

### Build the server (follow in order)

1. [Initial Setup](docs/Initial%20Setup.md) - Server creation and initial configuration
2. [Install LEMP Stack](docs/Install%20LEMP.md) - PHP, MariaDB, Nginx, Redis installation
3. [WordPress](docs/Wordpress.md) - First WordPress site setup
4. [SSL Let's Encrypt](docs/SSL%20Let's%20Encrypt.md) - Free SSL certificates
5. [Automation](docs/Automation.md) - Automated backups and maintenance
6. [Security Monitoring](docs/Security%20Monitoring.md) - Vulnerability and compromise scanning

### Operate the system (reference)

- [Managing Sites](docs/Managing%20Sites.md) - Create, list, remove, promote; blueprint, staging, restore
- [Configuration Reference](docs/Configuration%20Reference.md) - Every `server.conf` and registry field
- Every script in `apps/` supports `--help`
- [Roadmap](docs/Roadmap.md) - Planned security, performance and clarity work, with the findings and reasoning behind it

### Additional Workflows

- [Add Another Site](docs/Add%20Another%20Site.md) - Quick workflow for additional sites
- [Migrate Existing Site](docs/Migrate%20Existing%20Site.md) - Move WordPress from another server

## Automation Scripts

The scripts are driven by a **site registry** (`apps/sites.d/*.conf`, one hand-editable file per site) that records which database, files, and certificate belong to each site — so backups, monitoring, and removal never have to guess. Run any script with `--help` for its usage.

- **`apps/create-site.sh`** - Create a WordPress site (vanilla, or cloned from a blueprint)
  - Validates prerequisites, DNS, and free disk
  - Registers the site (intent-first), creates database, installs/clones WordPress
  - Configures nginx and obtains SSL
  - Resumable if interrupted (`add-site.sh` remains as an alias for one release)
- **`apps/promote-site.sh`** - Promote a dev site to its production domain (cert-first, dev domain becomes a 301 redirect)

- **`apps/list-sites.sh`** - Display WordPress site inventory
  - Shows status, storage, SSL, backups, errors
  - Compact table view or detailed reports
  - No WP-CLI required

- **`apps/restore-backup.sh`** - Restore WordPress from backup
  - Lists all sites and their backups
  - Validates backup integrity
  - Restores database and/or files
  - Creates safety backups before restoration

- **`apps/remove-site.sh`** - Remove WordPress production site completely
  - Safely removes nginx config, database, files, and SSL certificates
  - Blocks removal if staging sites exist (must remove staging first)
  - Multiple confirmation prompts for safety
  - Preserves wildcard certificates
  - Optional backup archive handling (delete/archive/keep)

- **`apps/backup.sh`** - Consolidated backup system
  - Single script for all site backups
  - Cascading frequency logic (daily/weekly/monthly)
  - Reads credentials from wp-config.php on-the-fly
  - Automatic cleanup of old backups

- **`apps/health-check.sh`** - Monitor server and site health
  - Checks disk space, SSL expiration, service status, and backup freshness
  - Tests site availability and database connectivity
  - Webhook notifications for critical issues (Make.com, Zapier, etc.)
  - Alert throttling to prevent notification spam

- **`apps/security-check.sh`** - Read-only WordPress security scanner
  - Fetches and caches the free Wordfence Intelligence vulnerability feed
  - Matches WordPress core, plugin, and theme versions without loading WordPress
  - Detects PHP in uploads and high-risk PHP execution patterns
  - Full mode verifies official WordPress core and WordPress.org plugin checksums
  - Writes JSON reports and sends throttled webhooks
  - Requires PHP CLI and curl; does **not** require WP-CLI

- **`apps/setup-staging-nginx.sh`** - Configure nginx/SSL for staging sites
  - Auto-discovers staging WordPress installations
  - Uses `staging.<parent-domain>` hostnames; files can live under `/staging`
  - Creates nginx configuration without caching
  - Smart SSL certificate detection (wildcard or specific)
  - Blocks search engines automatically
  - Works with any cloning plugin (WP Time Capsule, WP Staging, Duplicator, etc.)

- **`apps/remove-staging.sh`** - Remove staging site completely
  - Safely removes nginx config, SSL, database, and files
  - Extracts database credentials from wp-config.php
  - Multiple confirmation prompts for safety
  - Preserves wildcard certificates if in use

The scripts are optional - all manual steps are documented for learning and customization.

Run interactive scripts as the app user, not with `sudo`; they call `sudo` internally where needed. Root crontab is appropriate for unattended automation such as backups and quiet health checks.

## Stack Versions

- Ubuntu 24.04 LTS
- PHP 8.5
- MariaDB 10.11 LTS
- Nginx Mainline (1.29+)
- Redis 7.0+
- Certbot (APT-based)
