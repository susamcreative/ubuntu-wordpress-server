**Guides**: [1. Initial Setup](Initial%20Setup.md) → **2. Install LEMP** → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Install LEMP

Linux, nginx (say "engine x"), MariaDB and PHP. All three come from their makers instead of Ubuntu, so you get the current versions and their security fixes without waiting.

## Install PHP

Add the repository
```
curl -sSLo /tmp/debsuryorg-archive-keyring.deb https://packages.sury.org/debsuryorg-archive-keyring.deb
sudo dpkg -i /tmp/debsuryorg-archive-keyring.deb
printf 'Types: deb\nURIs: https://packages.sury.org/php/\nSuites: %s\nComponents: main\nSigned-By: /usr/share/keyrings/debsuryorg-archive-keyring.gpg\n' "$(lsb_release -cs)" | sudo tee /etc/apt/sources.list.d/php.sources
sudo apt update
```

Install PHP 8.5
```
sudo apt install php8.5-fpm php8.5-cli php8.5-mysql php8.5-curl php8.5-gd php8.5-imagick \
php8.5-intl php8.5-mbstring php8.5-redis php8.5-soap php8.5-xml php8.5-zip
```

When a plugin asks for another extension, for example `imap`, install it the same way: `sudo apt install php8.5-imap`.

Add the settings for WordPress. They live in a file of their own, so an update of PHP does not undo them
```
sudo cp ~/apps/templates/php-wordpress.ini /etc/php/8.5/fpm/conf.d/99-wordpress.ini
sudo php-fpm8.5 -t
sudo systemctl restart php8.5-fpm
```

Uploads can be 128 MB. To change that, change `upload_max_filesize` and `post_max_size` in this file, and `client_max_body_size` in `nginx/global/limits.conf`: the smallest of them decides.

## Install MariaDB

Add the repository of version 11.8, which gets updates until June 2028
```
curl -LsS https://r.mariadb.com/downloads/mariadb_repo_setup | sudo bash -s -- --mariadb-server-version=11.8
```

Install it
```
sudo apt install mariadb-server mariadb-client
```

Secure the installation
```
sudo mariadb-secure-installation
```

- Press Enter for the current root password (there is none)
- `y` to switch to unix_socket authentication
- `n` to change the root password
- `y` to the other four questions

Only the server's own root user can now log in to the database as root, with `sudo mariadb`. There is no password that could leak.

## Install nginx

Add the repository
```
curl -fsSL https://nginx.org/keys/nginx_signing.key | gpg --dearmor | sudo tee /usr/share/keyrings/nginx-archive-keyring.gpg >/dev/null
echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] https://nginx.org/packages/mainline/ubuntu $(lsb_release -cs) nginx" | sudo tee /etc/apt/sources.list.d/nginx.list
printf 'Package: nginx*\nPin: origin nginx.org\nPin-Priority: 900\n' | sudo tee /etc/apt/preferences.d/nginx-org
sudo apt update
```

Install it
```
sudo apt install nginx
sudo systemctl enable nginx
```

Make the configuration folder yours, and upload the configuration from your computer, in the folder of this repository
```
sudo chown -R _user_ /etc/nginx
```
```
scp -r nginx/* _server_alias_:/etc/nginx/
```

The files contain a placeholder for your username. This fills it in (the brackets keep the command itself unchanged when you replace placeholders in this guide)
```
grep -rl '_user[_]' /etc/nginx | xargs -r sed -i "s/_user[_]/$(whoami)/g"
```

Turn on the catch-all, which drops requests for domains that this server does not host
```
mkdir -p /etc/nginx/sites-enabled
ln -s /etc/nginx/sites-available/default /etc/nginx/sites-enabled/default
```

Test the configuration and start nginx
```
sudo nginx -t
sudo systemctl restart nginx
```

## Install Certbot

It gets free certificates from Let's Encrypt and renews them
```
sudo apt install certbot python3-certbot-nginx
```

Let it tell nginx about every new certificate. Otherwise nginx goes on using the old one until it expires
```
sudo mkdir -p /etc/letsencrypt/renewal-hooks/deploy
printf '#!/bin/sh\nsystemctl reload nginx\n' | sudo tee /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
sudo chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
```

## Install the Object Cache

Valkey keeps the results of database queries in memory. It is the open source continuation of Redis and works with every Redis plugin
```
sudo apt install valkey-server
```

By default, everybody on the server can read and change everything in it. Give it a memory limit and a file with logins, so that each website gets its own
```
printf '\naclfile /etc/valkey/users.acl\nmaxmemory 256mb\nmaxmemory-policy allkeys-lru\n' | sudo tee -a /etc/valkey/valkey.conf
echo 'user default on nopass resetkeys resetchannels -@all +ping' | sudo tee /etc/valkey/users.acl
sudo chown valkey:valkey /etc/valkey/users.acl
sudo chmod 640 /etc/valkey/users.acl
sudo systemctl restart valkey-server
```

It should answer `PONG`, and refuse everything else without a login
```
valkey-cli ping
valkey-cli get x
```

## Prepare Cache Clearing

nginx owns the files of its page cache, and a website is not allowed to touch them. These two files let a website ask for its cache to be cleared
```
for f in path service; do sed "s/_user[_]/$(whoami)/g" ~/apps/templates/wp-cache-purge@.$f | sudo tee /etc/systemd/system/wp-cache-purge@.$f; done
sudo systemctl daemon-reload
```

## Update These Automatically Too

Ubuntu's automatic updates cover only its own packages. Add the other three. You stay on PHP 8.5 and MariaDB 11.8, and get their fixes
```
echo 'Unattended-Upgrade::Origins-Pattern {
  "origin=nginx,codename=${distro_codename}";
  "origin=deb.sury.org,codename=${distro_codename}";
  "origin=MariaDB,codename=${distro_codename}";
};' | sudo tee /etc/apt/apt.conf.d/53wordpress-server
```

All three should be in this list
```
sudo unattended-upgrade --dry-run --debug 2>&1 | grep 'Allowed origins'
```

## Settings of the Scripts

Set at least your email address: the scripts use it for new sites and for Let's Encrypt. The file explains every setting
```
cp ~/apps/server.conf.example ~/apps/server.conf
chmod 600 ~/apps/server.conf
nano ~/apps/server.conf
```

**NEXT STEP** → [WordPress](Wordpress.md)
