**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → **5. Security Monitoring** → [6. Maintenance](Maintenance.md)

# Security Monitoring

`security-check.sh` looks for two things in every registered site: plugins, themes and WordPress versions with known vulnerabilities, and signs of a break-in. It only reads. It never changes, deletes or repairs anything, and it does not run any code of the site.

## Get the Vulnerability List

The list comes from Wordfence and is free. It needs a token:

1. Create a free account at [wordfence.com](https://www.wordfence.com/)
2. Open **Integrations** in the account and create an API token. (The licence key of the Wordfence plugin does not work here)
3. Put it into `~/apps/server.conf` as `WORDFENCE_API_TOKEN`

Test it
```
sudo ~/apps/security-check.sh --update-only
```

## Scan

A quick scan compares the versions with the list, looks for suspicious PHP code, and checks the most important settings. A full scan also compares WordPress and the plugins from WordPress.org with the original files. Premium plugins have no public originals, and the report says so
```
sudo ~/apps/security-check.sh --quick
sudo ~/apps/security-check.sh --full
sudo ~/apps/security-check.sh --full --site example.com
```

Let it run by itself: quick every six hours, full every night. Problems go to the same `WEBHOOK_URL` as those of the health check
```
sudo tee /etc/cron.d/wordpress-security <<'EOT'
15 */6 * * *  root  /home/_user_/apps/security-check.sh --quick --quiet  >> /home/_user_/logs/security.log 2>&1
30 3 * * *    root  /home/_user_/apps/security-check.sh --full --quiet   >> /home/_user_/logs/security.log 2>&1
EOT
```

## Read the Result

| Result | Meaning |
| --- | --- |
| `NO_INDICATORS` | Nothing found. That is not a proof that the site is clean |
| `ADVISORY` | Only hints that need no action |
| `REVIEW` | Something unusual that a person should look at |
| `EXPOSED` | A version with a known vulnerability is installed |
| `SUSPICIOUS` | Files that should not be there, or that differ from the original |
| `LIKELY_COMPROMISED` | Code that is typical for a break-in |
| `SCAN_INCOMPLETE` | A part could not be checked, for example because the list is too old |

The full report is in `~/logs/security-reports/latest.json`. It starts with `immediate_actions`, which are also shown on the screen, then `prompt_actions`, and then everything else.

**A vulnerable version.** The report names the lowest version that fixes all known problems of a plugin. If you cannot update to it, switch the plugin off, ask its maker for a fix, or accept the risk knowingly. An old version alone is never reported, only one with a known vulnerability. Whether your site uses the vulnerable part is something the scan cannot know.

**PHP files in the uploads folder.** nginx does not run them, but they rarely belong there. Look at them.

**Settings.** The scan reports a `wp-config.php` or code that others can read or change, weak security keys, debug output, and database copies, archives or key files in a public folder. The report never contains passwords or keys.

**Dev, staging and blueprint sites** are reported like all others, because they are usually public and forgotten. If yours are behind a login and only make noise, `SECURITY_QUIET_NONLIVE="yes"` in `~/apps/server.conf` limits them to signs of a break-in.

## When a Site Was Hacked

Do not delete or repair anything yet: you need the traces to find out how it happened.

1. Take the site offline: `sudo rm /etc/nginx/sites-enabled/example.com && sudo systemctl reload nginx`
2. Keep a copy of the files, the database, the logs and the report, and find out when it began
3. Remove the site with `remove-site.sh`. Its backups stay
4. Restore a backup from before the break-in with `restore-backup.sh`. After a removal, everything comes from the backup, `wp-config.php` too, which attackers like to change
5. The site is online again right away, so close the hole first: update or delete the plugin that was attacked
6. From a computer you trust, change the passwords of all WordPress users, and replace the eight keys in `wp-config.php`. That logs everybody out

**NEXT STEP** → [Maintenance](Maintenance.md)
