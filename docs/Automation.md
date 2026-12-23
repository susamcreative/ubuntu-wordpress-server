**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → **4. Automation** → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Automation

Backups, a watchman and tidy logs, all by themselves.

## Start the Jobs

Root runs them. This creates the schedule: backups at night, a health check every hour
```
sudo tee /etc/cron.d/wordpress-server <<'EOT'
0 2 * * *   root  /home/_user_/apps/backup.sh daily          >> /home/_user_/logs/backup.log 2>&1
30 2 * * 1  root  /home/_user_/apps/backup.sh weekly         >> /home/_user_/logs/backup.log 2>&1
0 3 1 * *   root  /home/_user_/apps/backup.sh monthly        >> /home/_user_/logs/backup.log 2>&1
0 * * * *   root  /home/_user_/apps/health-check.sh --quiet  >> /home/_user_/logs/health-check.log 2>&1
EOT
```

## Backups

Every site is backed up as often as `BACKUP_FREQ` in its [record](Managing%20Sites.md#the-records) says: `daily`, `weekly`, `monthly` or `none`. A weekly run also takes the daily sites, and a monthly run takes all but `none`.

An archive holds the files, the database and the record, so a site can be [restored](Managing%20Sites.md#restore-a-backup) from it even when it is gone. Archives are in `~/backups/`, and only root can read them.

How long they are kept is set in `~/apps/server.conf`. With the settings as they come, a daily site has about 55 copies, so plan the disk space. A site's newest backup is never deleted.

Try it now
```
sudo ~/apps/backup.sh daily
sudo ls -lh ~/backups/example.com/
```

### Keep a Copy Somewhere Else

Backups on the same server are lost together with it, and an attacker who becomes root can delete them. Copy them every night to storage at **another** provider. `rclone` works with nearly all of them (Amazon S3, Backblaze B2, Cloudflare R2, Hetzner and more), and encrypts the files before they leave
```
sudo apt install rclone
sudo rclone config
```

Create two remotes in the menu:

1. `n` → name `storage` → your provider, with a key for this one bucket only
2. `n` → name `offsite` → type `crypt` → remote `storage:your-bucket/wordpress` → choose passwords, and **save them outside the server**: nobody can read the copies without them

Copy once by hand, and look at the result
```
sudo rclone copy /home/_user_/backups offsite: --exclude '/*/pre-restore/**'
sudo rclone ls offsite: | head
```

Then every night
```
echo "0 5 * * *  root  rclone copy /home/_user_/backups offsite: --exclude '/*/pre-restore/**' >> /home/_user_/logs/offsite.log 2>&1" | sudo tee /etc/cron.d/wordpress-offsite
```

`copy` never deletes anything at the other end. Let your provider remove old files (a lifecycle rule), and turn on versioning or object lock if it has them.

### Test a Restore

A backup that you have never restored is a guess. Twice a year, restore one site, best on a second, empty server set up with these guides. That also shows that you could rebuild everything if this server were gone. Copy the archive there, then:
```
~/apps/restore-backup.sh example.com ~/example.com_daily_26.12.31_02.00.tar.gz
```

## Watch the Server

The health check looks at the disks, nginx, the database, PHP, the object cache, the renewal of certificates, and whether the backups and the security scan still run. For every site it checks that it answers, its certificate, its last backup, its errors, its database and its record.

Run it yourself
```
sudo ~/apps/health-check.sh
```

To be told about problems, set `WEBHOOK_URL` in `~/apps/server.conf`. Make.com, Zapier, n8n and others can turn it into an email or a message. `--force` sends a test. This is what arrives
```json
{
  "timestamp": "2026-12-31T14:00:01Z",
  "hostname": "web1",
  "level": "CRITICAL",
  "summary": "1 problem(s)",
  "issues": [
    {
      "severity": "critical",
      "category": "site",
      "resource": "example.com",
      "message": "does not answer",
      "action": "Look at /home/_user_/logs/example.com.error.log"
    }
  ]
}
```

A problem is sent when it is new or gets worse, and once a day while it lasts. The limits are settings in `~/apps/server.conf`.

The server cannot tell you that it is down itself. Let a service outside watch your most important site, for example UptimeRobot or Better Stack.

## Rotate the Logs

Logs grow without end. This keeps 14 days of them
```
sed "s/_user[_]/$(whoami)/g" ~/apps/templates/logrotate.conf | sudo tee /etc/logrotate.d/wordpress-server
sudo logrotate --force /etc/logrotate.d/wordpress-server
ls ~/logs
```

**NEXT STEP** → [Security Monitoring](Security%20Monitoring.md)
