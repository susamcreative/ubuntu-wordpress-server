**Guides**: [1. Initial Setup](Initial%20Setup.md) → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Certificates

A new site gets its certificate while you [create it](Wordpress.md). This page is for everything else: adding HTTPS later, renewal, and one certificate for all subdomains.

## Add HTTPS to a Site

For a site that was created with HTTP only, once its domain points here. For a subdomain, leave out the `www` part
```
sudo certbot certonly --nginx -d _domain_name_ -d www._domain_name_
```

Create its nginx configuration again, from the template with HTTPS (`template_no_caching.conf` for a site without the page cache)
```
sed 's/_domain_name[_]/_domain_name_/g; s/_siteuser[_]/_siteuser_/g' /etc/nginx/sites-available/template.conf | sudo tee /etc/nginx/sites-available/_domain_name_.conf
sudo nginx -t && sudo systemctl reload nginx
```

In WordPress, change both addresses in Settings → General to `https://`.

[SSL Labs](https://www.ssllabs.com/ssltest/) tests the result. It should be an A+.

## Renewal

Certbot checks twice a day and renews every certificate long before it expires. That also works for the shorter ones to come: Let's Encrypt certificates last 90 days now, 64 days from February 2027 and 45 days from February 2028.

Check that the timer runs, and that a renewal would work
```
systemctl list-timers certbot.timer
sudo certbot renew --dry-run
```

Let's Encrypt no longer sends an email when a certificate is about to expire. The [health check](Automation.md#watch-the-server) warns you instead.

## One Certificate for All Subdomains

A wildcard certificate covers `*.example.com`. Let's Encrypt gives it only to someone who can change the domain's DNS records, so certbot needs access to your DNS provider. This is how it works with Cloudflare.

Install the plugin
```
sudo apt install python3-certbot-dns-cloudflare
```

In Cloudflare, create an API token with the permission **Zone → DNS → Edit** for this one domain, and put it into a file that only root can read
```
sudo install -m 600 /dev/null /etc/letsencrypt/cloudflare.ini
echo 'dns_cloudflare_api_token = YOUR_TOKEN' | sudo tee /etc/letsencrypt/cloudflare.ini
```

Get the certificate. It renews itself like the others
```
sudo certbot certonly --dns-cloudflare --dns-cloudflare-credentials /etc/letsencrypt/cloudflare.ini -d example.com -d "*.example.com"
```

`create-site.sh` finds a wildcard certificate by itself and uses it for new subdomains.
