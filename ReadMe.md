# Ubuntu WordPress Server

Guides, configuration and scripts for your own WordPress server: Ubuntu 26.04 LTS, nginx, PHP 8.5, MariaDB 11.8 and Valkey. They work with any provider, any theme and any plugin.

- **Separated**: every website runs as a user of its own, so a hacked site cannot reach the others
- **Fast**: a page cache in nginx and an object cache in memory
- **Current**: everything that faces the internet installs its own security updates
- **Watched**: nightly backups, hourly health checks, and scans for vulnerable plugins and break-ins

## Set Up the Server

Follow these in order, once:

1. [Initial Setup](docs/Initial%20Setup.md): the server, your user, SSH, firewall
2. [Install LEMP](docs/Install%20LEMP.md): PHP, MariaDB, nginx, certificates, object cache
3. [WordPress](docs/Wordpress.md): your first site, and every site after it
4. [Automation](docs/Automation.md): backups, health checks, logs
5. [Security Monitoring](docs/Security%20Monitoring.md): vulnerabilities and signs of a break-in
6. [Maintenance](docs/Maintenance.md): what to do every month, and how to change versions

## Look Things Up

- [Managing Sites](docs/Managing%20Sites.md): remove, restore, start from a template, put live, staging
- [Migrate a Site](docs/Migrate%20Existing%20Site.md): bring a site from another server
- [Site Users](docs/Site%20Users.md): how the websites are separated, and how to work on their files
- [Certificates](docs/SSL%20Let's%20Encrypt.md): add HTTPS later, renewal, wildcards

## Scripts

Each one explains itself with `--help`.

| Script | What it does |
| --- | --- |
| `create-site.sh` | Creates a site: an empty WordPress, or a copy of your template |
| `remove-site.sh` | Removes a site, after saving its database |
| `list-sites.sh` | Shows all sites, or everything about one |
| `backup.sh`, `restore-backup.sh` | Back up all sites, bring one back |
| `promote-site.sh` | Gives a finished dev site its real domain |
| `setup-staging-nginx.sh` | Puts a staging copy online that a plugin made |
| `health-check.sh` | Checks the server and every site, and sends alerts |
| `security-check.sh` | Looks for vulnerable versions and signs of a break-in |
| `update.sh` | Installs all updates |

`tests/run.sh` tests them on macOS or Linux, with a database of its own. Nothing on your computer is changed.

## Credits and Licence

[MIT](LICENSE). The nginx configuration started from [SpinupWP's WordPress Nginx kit](https://github.com/spinupwp/wordpress-nginx) ([BSD 3-Clause](nginx/LICENSE-spinupwp)), and the setup follows their guide [Install WordPress on Ubuntu](https://spinupwp.com/install-wordpress-ubuntu/).
