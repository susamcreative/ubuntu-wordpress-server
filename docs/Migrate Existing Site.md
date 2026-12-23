**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Migrate a Site

This moves a WordPress site from another server to this one. You prepare and test everything while the old site stays online. Visitors only notice the last step, which takes a few minutes.

`example.com` is the site, `wp-example-com` its user on the new server, and `user@old-server` the login to the old one. Run the commands on the **new server**, unless it says otherwise.

## 1. Let the Servers Talk

Create a key, and add the line it shows to `~/.ssh/authorized_keys` on the old server
```
ssh-keygen -t ed25519 -N "" -f ~/.ssh/migration
cat ~/.ssh/migration.pub
```

Test it
```
ssh -i ~/.ssh/migration user@old-server
```

## 2. Create an Empty Site

The domain still points to the old server, so start without HTTPS
```
~/apps/create-site.sh example.com --vanilla --no-ssl
rm ~/new-site-example.com.txt
```

This creates the user, the database, the configuration and the record. The next steps replace the empty WordPress with your site. The logins of the old site stay valid.

## 3. Copy the Files

The new `wp-config.php` stays, because it has the new database login. Change `www/example.com` if the site is in another folder on the old server
```
sudo rsync -a --delete --exclude=/wp-config.php -e "ssh -i $HOME/.ssh/migration" user@old-server:www/example.com/ /home/_user_/www/example.com/
```

If the old server was set up with these guides, only root can read the files there: add `--rsync-path="sudo rsync"` here, and `sudo` before `grep` in step 4.

Look at what you copied. Delete plugins and themes that are not used, old backups and `.sql` files, and anything you do not recognize: a hidden break-in would move along.

## 4. Copy the Database

Find the old database's name, user, password and `$table_prefix`
```
ssh -i ~/.ssh/migration user@old-server 'grep -E "DB_NAME|DB_USER|DB_PASSWORD|table_prefix" www/example.com/wp-config.php'
```

Copy it into the new database. The first command finds the new name; the second asks for the old password
```
NEW_DB=$(sed -n 's/^DB_NAME="\(.*\)"/\1/p' ~/apps/sites.d/example.com.conf)
ssh -t -i ~/.ssh/migration user@old-server 'mysqldump --single-transaction -u OLD_USER -p OLD_NAME > example.sql'
ssh -i ~/.ssh/migration user@old-server 'cat example.sql; rm example.sql' | sudo mariadb "$NEW_DB"
```

Set the old site's table prefix in both places where the new one is: `$table_prefix` in `wp-config.php` and `TABLE_PREFIX` in the record
```
sudo nano /home/_user_/www/example.com/wp-config.php
nano ~/apps/sites.d/example.com.conf
```

If the old `wp-config.php` had other settings that the site needs, such as licence keys, copy them too.

## 5. Set the Permissions

```
sudo chown -R wp-example-com:wp-example-com ~/www/example.com
sudo find ~/www/example.com -type d -exec chmod 750 {} +
sudo find ~/www/example.com -type f -exec chmod 640 {} +
sudo chmod 600 ~/www/example.com/wp-config.php
```

## 6. Bring the Certificate

The old one stays valid on the new server until you have a new one. On the **old server**
```
sudo cp /etc/letsencrypt/live/example.com/fullchain.pem /etc/letsencrypt/live/example.com/privkey.pem ~/
sudo chown $(whoami) ~/fullchain.pem ~/privkey.pem
```

On the new server
```
mkdir -p /etc/nginx/ssl/example.com
scp -i ~/.ssh/migration user@old-server:fullchain.pem user@old-server:privkey.pem /etc/nginx/ssl/example.com/
chmod 600 /etc/nginx/ssl/example.com/privkey.pem
ssh -i ~/.ssh/migration user@old-server 'rm fullchain.pem privkey.pem'
```

Switch the site to HTTPS with it
```
sed 's/_domain_name[_]/example.com/g; s/_siteuser[_]/wp-example-com/g; s#/etc/letsencrypt/live/#/etc/nginx/ssl/#' /etc/nginx/sites-available/template.conf | sudo tee /etc/nginx/sites-available/example.com.conf
sudo nginx -t && sudo systemctl reload nginx
```

## 7. Test It

Your own computer can visit the new server before everybody else. Add this line to `/etc/hosts` (on Windows `C:\Windows\System32\drivers\etc\hosts`)
```
_ip_of_the_server_  example.com www.example.com
```

Open the site. Look at pages, images and forms, and log in to the dashboard. Set up the [caching plugins](Wordpress.md#set-up-caching) and remove the old site's caching plugin. Then **delete the line again**.

## 8. Move

Close the old site, so that no order or comment gets lost. On the **old server**
```
echo '<?php $upgrading = time();' | sudo tee ~/www/example.com/.maintenance
```

Open the old site and its dashboard: both have to say that the site is unavailable for maintenance. Go on only then.

Repeat step 3 with `--exclude=/.maintenance` added, the second half of step 4 and step 5. Only what changed is copied, so this is quick.

Now change the domain's DNS record to the new server's address.

## 9. Finish

Wait until the domain points here (`dig +short example.com`). Then get a certificate of its own and use it
```
sudo certbot certonly --nginx -d example.com -d www.example.com
sudo sed -i 's#/etc/nginx/ssl/#/etc/letsencrypt/live/#' /etc/nginx/sites-available/example.com.conf
sudo nginx -t && sudo systemctl reload nginx
rm -r /etc/nginx/ssl/example.com ~/.ssh/migration*
```

Make a first backup, and check that the site is in the list without a warning
```
sudo ~/apps/backup.sh daily
~/apps/list-sites.sh
```

Set up [email](Wordpress.md#set-up-email): the old server may have sent it in its own way. Keep the old server for one or two weeks before you delete it.

## When Something Is Wrong

- **"Error establishing a database connection"**: compare the database login in `wp-config.php` with the record
- **WordPress wants to be installed again**: the table prefix in `wp-config.php` is not the one of the old site
- **Images are missing**: repeat step 3, then step 5
- **You still see the old site**: remove the line from `/etc/hosts`, and check `dig +short example.com`
