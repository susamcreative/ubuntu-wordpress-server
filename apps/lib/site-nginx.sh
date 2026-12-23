#!/usr/bin/env bash
#
# site-nginx.sh — a site's nginx configuration and certificate
#

# The certificate folder that covers <domain>: its own, a wildcard, or one with several
# names. Certbot names the folder of a wildcard without "*.", so look inside the certificate.
find_certificate() {    # <domain>
    local dir
    if as_root test -f "${LETSENCRYPT_LIVE}/$1/fullchain.pem"; then printf '%s\n' "${LETSENCRYPT_LIVE}/$1"; return 0; fi
    while IFS= read -r dir; do
        case "$(as_root openssl x509 -in "$dir/fullchain.pem" -noout -checkhost "$1" 2>/dev/null)" in
            *'does match'*) printf '%s\n' "$dir"; return 0 ;;
        esac
    done < <(as_root find -L "$LETSENCRYPT_LIVE" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
    return 1
}

domain_resolves() { getent ahosts "$1" >/dev/null 2>&1; }

# Get a certificate for <domain>, and for www.<domain> when that name exists.
obtain_certificate() {  # <domain>
    local names=(-d "$1") mail=(-m "${CERTBOT_EMAIL:-}")
    ! domain_resolves "www.$1" || names+=(-d "www.$1")
    case "${CERTBOT_EMAIL:-}" in ''|*@example.com) mail=(--register-unsafely-without-email) ;; esac
    as_root certbot certonly --nginx "${names[@]}" --non-interactive --agree-tos "${mail[@]}" >/dev/null 2>&1
}

# Fill in a template from nginx/sites-available/.
render_site_config() {  # <template> <domain> <folder> <user> [certificate folder]
    sed -E "s#root +/home/[^;]*/www/_domain_name_;#root $3;#; s#/home/_user_#${APP_HOME}#g; \
        s#${LETSENCRYPT_LIVE}/_domain_name_/#${5:-${LETSENCRYPT_LIVE}/$2}/#g; \
        s#_siteuser_#$4#g; s#_domain_name_#$2#g" "$1"
}

reload_nginx() { as_root nginx -t >/dev/null 2>&1 && as_root systemctl reload nginx; }

# Install a site's configuration from standard input and load it. When nginx rejects the new
# one, the old one comes back.
install_site_config() { # <domain>
    local conf="${NGINX_AVAILABLE}/$1.conf" link="${NGINX_ENABLED}/$1" new old=''
    new="$(cat)"            # all of it first: the caller may be reading the file we replace
    [ -n "$new" ] || { warning "no nginx configuration for $1"; return 1; }
    ! as_root test -f "$conf" || old="$(as_root cat "$conf")"
    printf '%s\n' "$new" | as_root tee "$conf" >/dev/null && as_root ln -sfn "$conf" "$link" && reload_nginx && return 0
    warning "nginx rejected the configuration of $1: $(as_root nginx -t 2>&1 | grep -m1 emerg)"
    if [ -n "$old" ]; then printf '%s\n' "$old" | as_root tee "$conf" >/dev/null; else remove_site_config "$1"; fi
    reload_nginx; return 1
}

remove_site_config() { as_root rm -f "${NGINX_ENABLED}/$1" "${NGINX_AVAILABLE}/$1.conf"; }  # <domain>
