**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → **6. Maintenance**

# Maintenance

The server updates and watches itself. Half an hour a month is enough for the rest.

## Every Month

1. **Look at the sites**: `~/apps/list-sites.sh`. Every site should be up, with a recent backup and no warning below the list
2. **Run the health check**: `sudo ~/apps/health-check.sh`
3. **Update WordPress, plugins and themes** in every dashboard, and delete what you do not use
4. **Update the server**: make a snapshot at your provider, then `~/apps/update.sh`. It says when a restart is needed
5. **Check the copy of your backups** at the other provider: is last night's there?

Twice a year, [test a restore](Automation.md#test-a-restore).

## When the Server Is Slow

`htop` shows what uses the processor and the memory.

- **PHP at the top**: the user name shows the site. Its log in `~/logs/` often shows bots that try passwords or search the site
- **MariaDB at the top**: a plugin makes slow queries. The plugin Query Monitor shows which one
- **The disk is full**: `sudo du -xh --max-depth=2 / | sort -h | tail -20`

If `/var/log/php8.5-fpm.log` says `reached pm.max_children`, a busy site needs more PHP processes. Raise `pm.max_children` in `/etc/php/8.5/fpm/pool.d/_siteuser_.conf` step by step. Each process can use up to 256 MB of memory.

## Change the PHP Version

PHP 8.5 gets security fixes until the end of 2029. Versions can be installed side by side, so every site can move on its own. For example to 8.6:

1. Check that your plugins support it
2. Install it with the package list and settings from [Install PHP](Install%20LEMP.md#install-php), with 8.6 instead of 8.5
3. Move one site: its PHP pool and its scheduled tasks. Start with the one that matters least
   ```
   sudo mv /etc/php/8.5/fpm/pool.d/_siteuser_.conf /etc/php/8.6/fpm/pool.d/
   sudo systemctl reload php8.5-fpm; sleep 2; sudo systemctl reload php8.6-fpm
   sudo sed -i 's/php8\.5/php8.6/' /etc/cron.d/_siteuser_
   ```
4. Test the site. In WordPress, Tools → Site Health → Info → Server shows the version. To go back, repeat step 3 with the two numbers swapped

When all sites have moved, set `PHP_VERSION="8.6"` in `~/apps/server.conf`, so new sites get it too.

## Update These Scripts

Download the new version of this repository, and put your names back in place of the placeholders. On your computer, save the server's nginx files, then upload the new ones
```
ssh _server_alias_ 'tar -czf nginx-before.tar.gz -C /etc nginx'
scp -r apps/* _server_alias_:apps/
scp -r nginx/* _server_alias_:/etc/nginx/
```

On the server
```
grep -rl '_user[_]' /etc/nginx | xargs -r sed -i "s/_user[_]/$(whoami)/g"
sudo nginx -t && sudo systemctl reload nginx
```

Your settings, records and the configurations of your sites are never overwritten. What you changed in nginx's other files is in `nginx-before.tar.gz`. If the test fails, go back with `sudo tar -xzf ~/nginx-before.tar.gz -C /etc`.

## Move to a New Ubuntu Version

Ubuntu 26.04 gets updates until 2031. Do not upgrade a server that is in use: a lot can go wrong, and your sites are offline meanwhile. Set up a new server with these guides, [move the sites](Migrate%20Existing%20Site.md) one at a time, and delete the old one after a few weeks.
