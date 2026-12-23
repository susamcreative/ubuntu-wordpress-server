**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Managing Sites

The scripts in `~/apps/` do the daily work. Run them as your own user, not with `sudo`: they use it where it is needed. Only the three that cron runs need `sudo` by hand: `backup.sh`, `health-check.sh` and `security-check.sh`. Every script explains its options with `--help`.

## The Records

Every site has a record in `~/apps/sites.d/`, a small text file that says which database, folder and user belong to it. The scripts take everything from there. That is why removing or restoring a site never hits the wrong database: when the record and the site's `wp-config.php` disagree, they stop.

You can edit a record with `nano`. `example.com.conf.example` in the same folder explains every line. Afterwards, look at the list: problems are shown below it
```
~/apps/list-sites.sh
~/apps/list-sites.sh example.com
```

## Remove a Site

```
~/apps/remove-site.sh example.com
```

It shows what belongs to the site and asks separately about the database, the files and the backups. The database is saved to `~/backups/example.com/pre-removal/` before it is deleted. Certificates and users that another site needs stay.

## Restore a Backup

```
~/apps/restore-backup.sh example.com
```

It lists the backups and asks which one. `--database-only` and `--files-only` restore one half. The database and files from before are kept in `~/backups/example.com/pre-restore/`; delete them when you are happy with the result. If the files or the database cannot be restored, both are put back as they were.

A site that was removed comes back completely, with its user, certificate and nginx configuration.

The current `wp-config.php` stays, because it has the logins that work today. If that file is the problem, or the site was hacked, remove the site first and then restore it: everything comes from the backup then.

## Blueprints: Start Every Site From a Template

Set up one WordPress site the way you want every new site to be: theme, plugins, settings, first pages. Then open its record and make it a blueprint
```
TYPE="blueprint"
PROTECTED="true"
NAMESPACE="dev.example.com"
```

From now on, a new site is a copy of it. With a `NAMESPACE`, a short name is enough. This creates `client.dev.example.com`
```
~/apps/create-site.sh client
```

The copy gets its own database, user, logins and address, and is hidden from search engines. The namespace needs a [wildcard certificate](SSL%20Let's%20Encrypt.md#one-certificate-for-all-subdomains). `--vanilla` creates an empty WordPress anyway.

Keep the blueprint updated: every new site starts with its versions.

## Put a Copy Live

When the copy is finished, and its real domain points to this server:
```
~/apps/promote-site.sh client.dev.example.com client.com
```

The site moves to its real domain, daily backups start, search engines may come, and the old address sends visitors to the new one. If something fails before the site is live, the dev site is put back as it was.

The backups of the old address cannot be restored any more, because the live site uses that database now.

## Staging Copies

Plugins such as WP Staging or Duplicator copy a site into a folder, but cannot set up the server. This puts the copy online, without a page cache and hidden from search engines
```
~/apps/setup-staging-nginx.sh staging.example.com
```

A copy that still uses the live database is refused, because removing it would delete the live data. Anyone who knows the address can open a staging copy. If yours shows something private, protect it with a password (`auth_basic` in its nginx configuration).
