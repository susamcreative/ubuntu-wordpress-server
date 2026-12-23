**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → **3. WordPress** → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Create a WordPress Site

This page is for your first site and for every site after it. The script does everything in about ten seconds. [By hand](#by-hand) shows the same steps one by one.

(To bring a site from another server, see [Migrate a Site](Migrate%20Existing%20Site.md).)

## Point the Domain Here

At your domain registrar or DNS provider, create these records
```
A      example.com       _ip_of_the_server_
CNAME  www.example.com   example.com
```

It usually takes minutes, sometimes hours. This shows the server's address when it is done
```
dig +short example.com
```

## With the Script

```
~/apps/create-site.sh example.com
```

It checks everything first and never touches a folder, database or configuration that is there already. Then it creates the site's own [user](Site%20Users.md) and PHP pool, the database, WordPress, the certificate, the nginx configuration, the scheduled tasks and the [record](Managing%20Sites.md#the-records) for backups and scans.

At the end it shows the login, and keeps it in `~/new-site-example.com.txt`. Save it somewhere safe and delete the file.

`--no-ssl` creates the site before the domain points here, and `--no-cache` leaves out the page cache while you develop. `--help` shows all options. If the script stops halfway, fix what it says and run it again.

Then do the last two steps: [plugins](#set-up-caching) and [email](#set-up-email).

## By Hand

Replace `_domain_name_` with the domain, without `www`, and `_siteuser_` with `wp-` and the domain with dashes, for example `wp-example-com`. A user name has 32 characters at most, and every site needs its own.

### 1. The Site's User and PHP Pool

Create the user, and let nginx read its files
```
sudo adduser --disabled-password --gecos "" _siteuser_
sudo usermod -aG _siteuser_ www-data
```

Give it a PHP pool: PHP processes that run as this user
```
sed 's/_siteuser[_]/_siteuser_/g' ~/apps/templates/php-pool.conf | sudo tee /etc/php/8.5/fpm/pool.d/_siteuser_.conf
sudo php-fpm8.5 -t && sudo systemctl reload php8.5-fpm
```

### 2. The Database

```
sudo mariadb
```

Choose the three names and a long password
```
CREATE DATABASE _database_name_ CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_520_ci;
CREATE USER '_database_username_'@'localhost' IDENTIFIED BY '_database_password_';
GRANT ALL PRIVILEGES ON _database_name_.* TO '_database_username_'@'localhost';
exit;
```

### 3. The Files

```
sudo mkdir ~/www/_domain_name_
curl -fsSL https://wordpress.org/latest.tar.gz | sudo tar -xz -C ~/www/_domain_name_ --strip-components=1
sudo mkdir ~/www/_domain_name_/wp-content/uploads ~/www/_domain_name_/wp-content/upgrade
sudo cp ~/www/_domain_name_/wp-config-sample.php ~/www/_domain_name_/wp-config.php
```

### 4. The Object Cache Login

The site can use only keys that start with its own name. Note the password for the next step
```
CACHE_PASSWORD=$(openssl rand -hex 16); echo "$CACHE_PASSWORD"
echo "user _siteuser_ on >$CACHE_PASSWORD ~_siteuser_:* resetchannels +@all -@admin -@dangerous +info +flushdb" | sudo tee -a /etc/valkey/users.acl
sudo systemctl restart valkey-server
```

### 5. wp-config.php

Get random keys
```
curl -s https://api.wordpress.org/secret-key/1.1/salt/
```

Open the file
```
sudo nano ~/www/_domain_name_/wp-config.php
```

- Paste the keys over the eight lines that are there
- Fill in `DB_NAME`, `DB_USER` and `DB_PASSWORD`
- Right below `<?php`, add these lines
  ```
  define( 'WP_CACHE_KEY_SALT', '_domain_name_' );
  define( 'WP_REDIS_PREFIX', '_siteuser_:' );
  define( 'WP_REDIS_USERNAME', '_siteuser_' );
  define( 'WP_REDIS_PASSWORD', 'the password from step 4' );
  define( 'WP_REDIS_SELECTIVE_FLUSH', true );
  define( 'DISABLE_WP_CRON', true );
  define( 'FS_METHOD', 'direct' );
  ```

### 6. Permissions

The site's user owns everything, nginx reads through the group, and nobody else gets in. These lines are also the repair whenever permissions are wrong
```
sudo chown -R _siteuser_:_siteuser_ ~/www/_domain_name_
sudo find ~/www/_domain_name_ -type d -exec chmod 750 {} +
sudo find ~/www/_domain_name_ -type f -exec chmod 640 {} +
sudo chmod 600 ~/www/_domain_name_/wp-config.php
```

### 7. The Certificate and nginx

Get the certificate. The domain has to point here already. For a subdomain, leave out the `www` part
```
sudo certbot certonly --nginx -d _domain_name_ -d www._domain_name_
```

Create the configuration from the template, turn it on and load it. For a site without the page cache, use `template_no_caching.conf`; without HTTPS, `template_no_ssl.conf`
```
sed 's/_domain_name[_]/_domain_name_/g; s/_siteuser[_]/_siteuser_/g' /etc/nginx/sites-available/template.conf | sudo tee /etc/nginx/sites-available/_domain_name_.conf
sudo ln -s /etc/nginx/sites-available/_domain_name_.conf /etc/nginx/sites-enabled/_domain_name_
sudo nginx -t && sudo systemctl reload nginx
```

### 8. The Installation

Open `https://_domain_name_` right away: until you finish, anyone who finds the address can do it. Do not use the name `admin`, which bots try first.

### 9. Scheduled Tasks and Cache Clearing

WordPress runs its scheduled tasks, such as planned posts and update checks, while visitors wait. Let the server do it
```
echo '*/5 * * * * _siteuser_ /usr/bin/php8.5 /home/_user_/www/_domain_name_/wp-cron.php >/dev/null 2>&1' | sudo tee /etc/cron.d/_siteuser_
```

Let the site ask for its page cache to be cleared
```
sudo mkdir -p ~/cache/_domain_name_ ~/purge/_domain_name_/zone
sudo chown www-data:www-data ~/cache/_domain_name_
sudo chown -R _siteuser_:_siteuser_ ~/purge/_domain_name_
sudo chmod 700 ~/cache/_domain_name_ ~/purge/_domain_name_
sudo systemctl enable --now wp-cache-purge@_domain_name_.path
```

### 10. The Record

Without a [record](Managing%20Sites.md#the-records) the site gets no backups and no security scans
```
cp ~/apps/sites.d/example.com.conf.example ~/apps/sites.d/_domain_name_.conf
nano ~/apps/sites.d/_domain_name_.conf
```

Check it: the site has to be in the list, without a warning below it
```
~/apps/list-sites.sh
```

## Set Up Caching

In the WordPress dashboard, install two plugins by Till Krüss:

- **Redis Object Cache**: Settings → Redis → Enable Object Cache
- **Nginx Cache**: Tools → Nginx Cache → set the Cache Zone Path to `/home/_user_/purge/_domain_name_/zone`, and turn on the automatic purge

Open a page twice while logged out. The second time, this shows `HIT`
```
curl -sI https://_domain_name_ | grep -i fastcgi-cache
```

A page that sets a cookie, or that says it must not be cached, is never cached. That covers WooCommerce's cart, checkout and account pages in every language. If you never see `HIT`, one of your plugins sets a cookie on every page: `/etc/nginx/global/server/fastcgi-cache.conf` explains what you can do.

## Set Up Email

WordPress sends password resets, orders and notices by email, and mail from a new server ends up in spam or is blocked. Do not run a mail server for this. Use a service such as Amazon SES, Postmark, Mailgun or Brevo, or the mailbox you have, with an SMTP plugin. Then request a password reset for yourself, and check that it arrives.

## Update WordPress

WordPress can update itself. Turn on automatic updates for plugins too (Plugins → Enable auto-updates), at least for those that you do not test first: an outdated plugin is how most sites are hacked. Delete plugins and themes that you do not use, because they can be attacked even when they are off.

## When Something Is Wrong

**The site shows an error.** Look at its log: `tail ~/logs/_domain_name_.error.log`

**The certificate could not be created.** The domain does not point here yet. Create the site with `--no-ssl`, and [add HTTPS](SSL%20Let's%20Encrypt.md#add-https-to-a-site) later.

**You lost the WordPress login.** Use "Lost your password?" on the login page. Without email, set a new password in the database (`sudo mariadb`). The record has the names
```
UPDATE `DB_NAME`.`TABLE_PREFIXusers` SET user_pass = MD5('a-long-new-password') WHERE user_login = 'your-login';
```

**NEXT STEP** → [Automation](Automation.md)
