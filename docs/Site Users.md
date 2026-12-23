**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Site Users

Every website on the server runs as a system user of its own.

## Why

Most hacked WordPress sites are hacked through an outdated plugin. The attacker can then do whatever PHP can do. When all sites share one user, that means reading every site's database password, changing every site's files, and hiding a way back in on each of them. Cleaning one site does not help.

With one user per site, the damage stops at that site:

| A hacked site can | Shared user | Own user |
| --- | --- | --- |
| Read another site's `wp-config.php` | yes | no |
| Change another site's files | yes | no |
| Read the backups and other sites' logs | yes | no |
| Change the scripts that run as root | possible | no |
| Read or change another site's object cache | yes | no |

It does not replace updates: the hacked site itself is still lost until you clean it. It can also empty the object cache of all sites, which makes them slower for a moment.

## How It Works

- **The site's user** owns its files. `example.com` becomes `wp-example-com`. It has no password, and nobody can log in as it unless you add an SSH key.
- **The site's PHP pool** runs as that user. A pool is a small group of PHP processes. It starts when a visitor comes and stops after a quiet minute, so many quiet sites cost no memory.
- **nginx** is a member of the site's group. It can read the files it has to serve, but not `wp-config.php`.
- **Everybody else** is kept out: folders have the permissions `750`, files `640`, and `wp-config.php` `600`.
- **WordPress can update itself,** because its PHP owns the files.
- **A staging copy** that a plugin made inside a site runs as the same user as that site.

`create-site.sh` sets this up. [By hand](Wordpress.md#by-hand), it is steps 1, 4, 6 and 9.

## Work on a Site's Files

The files are not yours any more, so act as the site's user. New files then belong to the right user from the start
```
sudo -u _siteuser_ nano ~/www/_domain_name_/wp-content/themes/my-theme/style.css
```

To let someone upload files to this one site over SFTP, add their public key to the site's user. They log in as `_siteuser_`, find the site in `/home/_user_/www/_domain_name_`, and reach no other
```
sudo -u _siteuser_ mkdir -p -m 700 /home/_siteuser_/.ssh
sudo -u _siteuser_ nano /home/_siteuser_/.ssh/authorized_keys
```
