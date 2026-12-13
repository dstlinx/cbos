#!/bin/sh
# Web Module Configure Script
# Generates nginx/caddy configs from /etc/cbos/modules/web.yaml
# Manages SSL certificates via acme.sh

set -eu

CBOS_ROOT="${CBOS_ROOT:-/opt/cbos}"
CONFIG_FILE="/etc/cbos/modules/web.yaml"
NGINX_SITES_DIR="/etc/nginx/sites-available"
NGINX_ENABLED_DIR="/etc/nginx/sites-enabled"
CADDY_SITES_DIR="/etc/cbos/web/sites-enabled"
SSL_DIR="/etc/ssl/cbos"
ACME_DIR="/var/www/acme"

log() {
    echo "[web/configure] $*"
}

error() {
    echo "[web/configure ERROR] $*" >&2
    exit 1
}

if [ "$(id -u)" -ne 0 ]; then
    error "This script must be run as root"
fi

if [ ! -f "$CONFIG_FILE" ]; then
    error "Config file not found: $CONFIG_FILE"
fi

mkdir -p "$NGINX_SITES_DIR" "$NGINX_ENABLED_DIR" "$CADDY_SITES_DIR" "$SSL_DIR" "$ACME_DIR"
chown -R nginx:nginx "$ACME_DIR"

generate_site_configs() {
    log "Generating site configurations..."

    if command -v python3 >/dev/null 2>&1; then
        generate_with_python
    else
        generate_with_shell
    fi
}

generate_with_python() {
    python3 << 'PYEOF'
import yaml
import os
import sys

config_file = "/etc/cbos/modules/web.yaml"
nginx_sites_dir = "/etc/nginx/sites-available"
nginx_enabled_dir = "/etc/nginx/sites-enabled"
caddy_sites_dir = "/etc/cbos/web/sites-enabled"
ssl_dir = "/etc/ssl/cbos"
acme_dir = "/var/www/acme"

with open(config_file) as f:
    config = yaml.safe_load(f)

sites = config.get('sites', [])
nginx_config = config.get('nginx', {})
caddy_config = config.get('caddy', {})
acme_config = config.get('acme', {})

default_cert = f"{ssl_dir}/default.cer"
default_key = f"{ssl_dir}/default.key"
default_fullchain = f"{ssl_dir}/default.fullchain.cer"

if not os.path.exists(default_cert):
    os.system(f"openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -keyout {default_key} -out {default_cert} -days 365 -subj '/CN=localhost' 2>/dev/null")
    os.system(f"cp {default_cert} {default_fullchain}")

for site in sites:
    name = site.get('name')
    site_type = site.get('type')
    domain = site.get('domain')
    root = site.get('root', f"/var/www/{name}")
    upstream = site.get('upstream')
    php_fpm = site.get('php_fpm', 'unix:/run/php/php8.2-fpm.sock')
    ssl_config = site.get('ssl', {})
    ssl_enabled = ssl_config.get('enabled', True)
    email = ssl_config.get('email', acme_config.get('email', 'admin@localhost'))
    staging = ssl_config.get('staging', acme_config.get('staging', False))
    headers = site.get('headers', {})
    locations = site.get('locations', [])
    try_files = site.get('try_files', '$uri $uri/ =404')

    if not name or not site_type or not domain:
        print(f"Skipping invalid site: {site}")
        continue

    cert_file = f"{ssl_dir}/{domain}.cer"
    key_file = f"{ssl_dir}/{domain}.key"
    fullchain_file = f"{ssl_dir}/{domain}.fullchain.cer"

    if not os.path.exists(cert_file):
        cert_file = default_cert
        key_file = default_key
        fullchain_file = default_fullchain

    extra_headers = ""
    for k, v in headers.items():
        extra_headers += f"{k}={v}\n"

    nginx_locations = ""
    for loc in locations:
        path = loc.get('path', '/')
        proxy_pass = loc.get('proxy_pass')
        loc_root = loc.get('root')
        loc_try_files = loc.get('try_files', '$uri $uri/ =404')
        nginx_locations += f"""
    location {path} {{
"""
        if proxy_pass:
            nginx_locations += f"""        proxy_pass {proxy_pass};
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
"""
        elif loc_root:
            nginx_locations += f"""        root {loc_root};
        try_files {loc_try_files};
"""
        nginx_locations += f"""    }}
"""

    caddy_locations = ""
    for loc in locations:
        path = loc.get('path', '/')
        proxy_pass = loc.get('proxy_pass')
        loc_root = loc.get('root')
        caddy_locations += f"""
    handle_path {path} {{
"""
        if proxy_pass:
            caddy_locations += f"""        reverse_proxy {proxy_pass}
"""
        elif loc_root:
            caddy_locations += f"""        root * {loc_root}
        file_server
"""
        caddy_locations += f"""    }}
"""

    nginx_conf = f"{nginx_sites_dir}/{name}.conf"
    if site_type == 'static':
        with open(nginx_conf, 'w') as f:
            f.write(f"""server {{
    listen 80;
    listen [::]:80;
    server_name {domain};

    location /.well-known/acme-challenge/ {{
        root {acme_dir};
        try_files $uri =404;
    }}

    location / {{
        return 301 https://$server_name$request_uri;
    }}
}}

server {{
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name {domain};

    root {root};
    index index.html index.htm;

    ssl_certificate {cert_file};
    ssl_certificate_key {key_file};

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
{extra_headers}    location / {{
        try_files {try_files};
    }}

    location ~ /\. {{
        deny all;
        access_log off;
        log_not_found off;
    }}

    location ~* \\.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2|ttf|eot)$ {{
        expires 1y;
        add_header Cache-Control "public, immutable";
        access_log off;
    }}
{nginx_locations}}}
""")
    elif site_type == 'proxy':
        with open(nginx_conf, 'w') as f:
            f.write(f"""server {{
    listen 80;
    listen [::]:80;
    server_name {domain};

    location /.well-known/acme-challenge/ {{
        root {acme_dir};
        try_files $uri =404;
    }}

    location / {{
        return 301 https://$server_name$request_uri;
    }}
}}

server {{
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name {domain};

    ssl_certificate {cert_file};
    ssl_certificate_key {key_file};

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
{extra_headers}    location / {{
        proxy_pass {upstream};
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;
        proxy_cache_bypass $http_upgrade;
        proxy_http_version 1.1;
        proxy_read_timeout 90s;
        proxy_send_timeout 90s;
    }}
{nginx_locations}}}
""")
    elif site_type == 'php':
        with open(nginx_conf, 'w') as f:
            f.write(f"""server {{
    listen 80;
    listen [::]:80;
    server_name {domain};

    location /.well-known/acme-challenge/ {{
        root {acme_dir};
        try_files $uri =404;
    }}

    location / {{
        return 301 https://$server_name$request_uri;
    }}
}}

server {{
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name {domain};

    root {root};
    index index.php index.html index.htm;

    ssl_certificate {cert_file};
    ssl_certificate_key {key_file};

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
{extra_headers}    location / {{
        try_files $uri $uri/ /index.php?$query_string;
    }}

    location ~ \\.php$ {{
        fastcgi_pass {php_fpm};
        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_intercept_errors off;
        fastcgi_buffer_size 16k;
        fastcgi_buffers 4 16k;
        fastcgi_connect_timeout 300;
        fastcgi_send_timeout 300;
        fastcgi_read_timeout 300;
    }}

    location ~ /\. {{
        deny all;
        access_log off;
        log_not_found off;
    }}

    location ~* \\.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2|ttf|eot)$ {{
        expires 1y;
        add_header Cache-Control "public, immutable";
        access_log off;
    }}
{nginx_locations}}}
""")

    caddy_conf = f"{caddy_sites_dir}/{name}.caddy"
    if site_type == 'static':
        with open(caddy_conf, 'w') as f:
            f.write(f"""{domain} {{
    root * {root}
    encode gzip zstd
{extra_headers}    @static {{
        path *.js *.css *.png *.jpg *.jpeg *.gif *.ico *.svg *.woff *.woff2 *.ttf *.eot
    }}
    header @static Cache-Control "public, immutable"
    header @static Expires "max-age=31536000"

    try_files {try_files}
    file_server
{caddy_locations}}}
""")
    elif site_type == 'proxy':
        with open(caddy_conf, 'w') as f:
            f.write(f"""{domain} {{
    encode gzip zstd
{extra_headers}    reverse_proxy {upstream} {{
        header_up Host {{host}}
        header_up X-Real-IP {{remote}}
        header_up X-Forwarded-For {{remote}}
        header_up X-Forwarded-Proto {{scheme}}
        header_up X-Forwarded-Host {{host}}
        header_up X-Forwarded-Port {{port}}
    }}
{caddy_locations}}}
""")
    elif site_type == 'php':
        with open(caddy_conf, 'w') as f:
            f.write(f"""{domain} {{
    root * {root}
    encode gzip zstd
{extra_headers}    php_fastcgi {php_fpm}

    @static {{
        path *.js *.css *.png *.jpg *.jpeg *.gif *.ico *.svg *.woff *.woff2 *.ttf *.eot
    }}
    header @static Cache-Control "public, immutable"
    header @static Expires "max-age=31536000"

    file_server
{caddy_locations}}}
""")

    print(f"Generated configs for {name} ({domain})")

for site in sites:
    if site.get('ssl', {}).get('enabled', True):
        domain = site.get('domain')
        email = site.get('ssl', {}).get('email', acme_config.get('email', 'admin@localhost'))
        staging = site.get('ssl', {}).get('staging', acme_config.get('staging', False))
        ca = acme_config.get('ca', 'letsencrypt')

        cert_file = f"{ssl_dir}/{domain}.cer"
        key_file = f"{ssl_dir}/{domain}.key"
        fullchain_file = f"{ssl_dir}/{domain}.fullchain.cer"

        if not os.path.exists(cert_file):
            print(f"Issuing certificate for {domain}...")
            ca_url = "https://acme-staging-v02.api.letsencrypt.org/directory" if staging else "https://acme-v02.api.letsencrypt.org/directory"
            if ca == 'zerossl':
                ca_url = "https://acme.zerossl.com/v2/DV90"
            elif ca == 'buypass':
                ca_url = "https://api.buypass.com/acme/directory"

            cmd = f"acme.sh --issue -d {domain} -w {acme_dir} --keylength ec-256 --server {ca_url} --cert-file {cert_file} --key-file {key_file} --fullchain-file {fullchain_file} --reloadcmd 'rc-service nginx reload && rc-service caddy reload'"
            if email:
                cmd += f" --accountemail {email}"
            result = os.system(cmd)
            if result != 0:
                print(f"Warning: Certificate issuance failed for {domain}")

print("Configuration generation complete.")
PYEOF
}

generate_with_shell() {
    log "Python3 not available, using cbos-web-gen for generation..."
    /usr/local/bin/cbos-web-gen generate
}

site_add() {
    local name=$1
    local site_type=$2
    local domain=$3
    local root=$4
    local upstream=$5
    local php_fpm=$6

    if [ -z "$name" ] || [ -z "$site_type" ] || [ -z "$domain" ]; then
        error "Usage: site-add <name> <type> <domain> [root] [upstream] [php_fpm]"
    fi

    log "Adding site $name ($site_type) for $domain..."

    case "$site_type" in
        static)
            mkdir -p "${root:-/var/www/$name}"
            echo "<h1>Welcome to $domain</h1>" > "${root:-/var/www/$name}/index.html"
            chown -R nginx:nginx "${root:-/var/www/$name}"
            ;;
        proxy)
            if [ -z "$upstream" ]; then
                error "Upstream required for proxy type"
            fi
            ;;
        php)
            mkdir -p "${root:-/var/www/$name}"
            echo "<?php phpinfo(); ?>" > "${root:-/var/www/$name}/index.php"
            chown -R nginx:nginx "${root:-/var/www/$name}"
            ;;
        *)
            error "Unknown site type: $site_type"
            ;;
    esac

    log "Site added. Run 'configure.sh generate' to create configs."
}

site_remove() {
    local name=$1
    if [ -z "$name" ]; then
        error "Site name required"
    fi

    log "Removing site: $name"
    rm -f "${NGINX_SITES_DIR}/${name}.conf"
    rm -f "${NGINX_ENABLED_DIR}/${name}.conf"
    rm -f "${CADDY_SITES_DIR}/${name}.caddy"
    rm -rf "/var/www/${name}"
    log "Site $name removed."
}

site_enable() {
    local name=$1
    if [ -z "$name" ]; then
        error "Site name required"
    fi

    if [ ! -f "${NGINX_SITES_DIR}/${name}.conf" ]; then
        error "Site config not found: ${NGINX_SITES_DIR}/${name}.conf"
    fi

    ln -sf "${NGINX_SITES_DIR}/${name}.conf" "${NGINX_ENABLED_DIR}/${name}.conf"
    log "Site $name enabled. Reload nginx: rc-service nginx reload"
}

site_disable() {
    local name=$1
    if [ -z "$name" ]; then
        error "Site name required"
    fi

    rm -f "${NGINX_ENABLED_DIR}/${name}.conf"
    log "Site $name disabled. Reload nginx: rc-service nginx reload"
}

cert_issue() {
    local domain=$1
    local email=$2
    local staging=$3

    if [ -z "$domain" ]; then
        error "Domain required"
    fi

    email=${email:-"admin@localhost"}
    staging=${staging:-"false"}

    log "Issuing certificate for $domain..."

    ca_url="https://acme-v02.api.letsencrypt.org/directory"
    if [ "$staging" = "true" ]; then
        ca_url="https://acme-staging-v02.api.letsencrypt.org/directory"
    fi

    acme.sh --issue -d "$domain" -w "$ACME_DIR" \
        --keylength ec-256 \
        --server "$ca_url" \
        --cert-file "${SSL_DIR}/${domain}.cer" \
        --key-file "${SSL_DIR}/${domain}.key" \
        --fullchain-file "${SSL_DIR}/${domain}.fullchain.cer" \
        --accountemail "$email" \
        --reloadcmd "rc-service nginx reload && rc-service caddy reload" || error "Certificate issuance failed"

    log "Certificate issued for $domain"
}

cert_renew() {
    local domain=$1
    if [ -z "$domain" ]; then
        error "Domain required"
    fi

    log "Renewing certificate for $domain..."
    acme.sh --renew -d "$domain" --ecc --force || error "Certificate renewal failed"
    log "Certificate renewed for $domain"
}

cert_list() {
    log "Certificate status:"
    for cert in "$SSL_DIR"/*.cer; do
        if [ -f "$cert" ] && [ "$(basename "$cert")" != "default.cer" ]; then
            domain=$(basename "$cert" .cer)
            expiry=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2)
            echo "  $domain: expires $expiry"
        fi
    done
}

validate() {
    log "Validating configurations..."
    nginx -t || error "Nginx configuration test failed"
    caddy validate --config /etc/caddy/Caddyfile || error "Caddy configuration test failed"
    log "All configurations valid."
}

reload_services() {
    log "Reloading services..."
    rc-service nginx reload || error "Nginx reload failed"
    rc-service caddy reload || error "Caddy reload failed"
    log "Services reloaded."
}

case "${1:-}" in
    generate)
        generate_site_configs
        ;;
    site-add)
        site_add "$2" "$3" "$4" "$5" "$6" "$7"
        ;;
    site-remove)
        site_remove "$2"
        ;;
    site-enable)
        site_enable "$2"
        ;;
    site-disable)
        site_disable "$2"
        ;;
    cert-issue)
        cert_issue "$2" "$3" "$4"
        ;;
    cert-renew)
        cert_renew "$2"
        ;;
    cert-list)
        cert_list
        ;;
    validate)
        validate
        ;;
    reload)
        reload_services
        ;;
    *)
        cat << EOF
Usage: $0 <command> [args]

Commands:
  generate                    Generate all vhost configs from $CONFIG_FILE
  site-add <name> <type> <domain> [root] [upstream] [php_fpm]  Add a new site
  site-remove <name>          Remove a site
  site-enable <name>          Enable a site
  site-disable <name>         Disable a site
  cert-issue <domain> [email] [staging]  Issue SSL certificate
  cert-renew <domain>         Renew SSL certificate
  cert-list                   List certificates with expiry
  validate                    Validate nginx and caddy configs
  reload                      Reload nginx and caddy

Site types: static, proxy, php
EOF
        exit 1
        ;;
esac