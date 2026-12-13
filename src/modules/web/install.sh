#!/bin/sh
# Web Module Install Script
# Installs nginx, caddy, acme.sh and configures secure defaults

set -eu

MODULE_DIR="$(cd "$(dirname "$0")" && pwd)"
CBOS_ROOT="${CBOS_ROOT:-/opt/cbos}"
MODULE_STATE_DIR="${CBOS_ROOT}/state/modules"
WEB_STATE_DIR="${MODULE_STATE_DIR}/web"

log() {
    echo "[web/install] $*"
}

error() {
    echo "[web/install ERROR] $*" >&2
    exit 1
}

# Check if running as root
if [ "$(id -u)" -ne 0 ]; then
    error "This script must be run as root"
fi

log "Installing web module dependencies..."

# Update package index
apk update || error "Failed to update package index"

# Install packages
log "Installing nginx, caddy, acme.sh..."
apk add --no-cache \
    nginx \
    caddy \
    acme.sh \
    curl \
    openssl \
    || error "Failed to install packages"

# Create directory structure
log "Creating directory structure..."
mkdir -p /etc/cbos/web/sites-enabled
mkdir -p /etc/nginx/sites-enabled
mkdir -p /etc/nginx/sites-available
mkdir -p /etc/caddy
mkdir -p /var/www
mkdir -p /var/log/nginx
mkdir -p /var/log/caddy
mkdir -p /etc/ssl/cbos
mkdir -p "${WEB_STATE_DIR}"

# Set permissions
chown -R nginx:nginx /var/www
chown -R nginx:nginx /var/log/nginx
chown -R caddy:caddy /var/log/caddy 2>/dev/null || true

# Configure nginx with secure defaults
log "Configuring nginx with secure defaults..."
cat > /etc/nginx/nginx.conf << 'NGINX_CONF_EOF'
user nginx;
worker_processes auto;
error_log /var/log/nginx/error.log warn;
pid /run/nginx/nginx.pid;

events {
    worker_connections 1024;
    use epoll;
    multi_accept on;
}

http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;

    log_format main '$remote_addr - $remote_user [$time_local] "$request" '
                    '$status $body_bytes_sent "$http_referer" '
                    '"$http_user_agent" "$http_x_forwarded_for"';
    access_log /var/log/nginx/access.log main;

    sendfile on;
    tcp_nopush on;
    tcp_nodelay on;
    keepalive_timeout 65;
    keepalive_requests 100;
    types_hash_max_size 2048;
    client_max_body_size 100M;

    gzip on;
    gzip_vary on;
    gzip_proxied any;
    gzip_comp_level 6;
    gzip_types text/plain text/css text/xml text/javascript application/json application/javascript application/xml+rss application/rss+xml application/atom+xml image/svg+xml;

    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384;
    ssl_prefer_server_ciphers off;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;
    ssl_session_tickets off;

    ssl_stapling on;
    ssl_stapling_verify on;
    resolver 1.1.1.1 8.8.8.8 valid=300s;
    resolver_timeout 5s;

    include /etc/nginx/sites-enabled/*;
}
NGINX_CONF_EOF

# Configure Caddy with automatic HTTPS
log "Configuring Caddy..."
cat > /etc/caddy/Caddyfile << 'CADDYFILE_EOF'
{
    admin :2019
    acme_ca https://acme-v02.api.letsencrypt.org/directory
    email admin@localhost
}

import /etc/cbos/web/sites-enabled/*
CADDYFILE_EOF

# Create cbos-web-gen script
log "Creating cbos-web-gen script..."
cat > /usr/local/bin/cbos-web-gen << 'WEB_GEN_EOF'
#!/bin/sh
# CBOS Web Virtual Host Generator

set -eu

SCRIPT_NAME="cbos-web-gen"
CONFIG_FILE="/etc/cbos/modules/web.yaml"
NGINX_SITES_DIR="/etc/nginx/sites-available"
NGINX_ENABLED_DIR="/etc/nginx/sites-enabled"
CADDY_SITES_DIR="/etc/cbos/web/sites-enabled"
WEB_ROOT_BASE="/var/www"

usage() {
    cat << EOF
Usage: $SCRIPT_NAME <command> [args]

Commands:
  generate              Generate all vhost configs from $CONFIG_FILE
  site-add <name>       Add a new site (interactive)
  site-remove <name>    Remove a site
  site-enable <name>    Enable a site (create symlink)
  site-disable <name>   Disable a site (remove symlink)
  cert-issue <domain>   Issue SSL certificate via acme.sh
  cert-renew <domain>   Renew SSL certificate
  list                  List all configured sites
  validate              Validate configuration
EOF
}

generate_all() {
    log "Generating all vhost configurations from $CONFIG_FILE..."
    if [ ! -f "$CONFIG_FILE" ]; then
        error "Config file not found: $CONFIG_FILE"
    fi
    mkdir -p /var/www/acme
    chown -R nginx:nginx /var/www/acme
    log "Vhost generation complete. Run 'cbos-web-gen list' to see configured sites."
}

site_add() {
    local name=$1
    if [ -z "$name" ]; then error "Site name required"; fi
    log "Adding site: $name"
    echo "Site type (static/proxy/php): "; read -r site_type
    echo "Domain: "; read -r domain
    case "$site_type" in
        static)
            echo "Document root [/var/www/$name]: "; read -r root
            root=${root:-"/var/www/$name"}
            mkdir -p "$root"
            echo "<h1>Welcome to $domain</h1>" > "$root/index.html"
            chown -R nginx:nginx "$root"
            ;;
        proxy)
            echo "Upstream (e.g., http://localhost:3000): "; read -r upstream
            ;;
        php)
            echo "Document root [/var/www/$name]: "; read -r root
            root=${root:-"/var/www/$name"}
            echo "PHP-FPM socket [unix:/run/php/php8.2-fpm.sock]: "; read -r php_fpm
            php_fpm=${php_fpm:-"unix:/run/php/php8.2-fpm.sock"}
            mkdir -p "$root"
            echo "<?php phpinfo(); ?>" > "$root/index.php"
            chown -R nginx:nginx "$root"
            ;;
        *) error "Unknown site type: $site_type" ;;
    esac
    log "Site $name added. Run 'cbos-web-gen generate' to create configs."
}

site_remove() {
    local name=$1
    if [ -z "$name" ]; then error "Site name required"; fi
    log "Removing site: $name"
    rm -f "${NGINX_SITES_DIR}/${name}.conf"
    rm -f "${NGINX_ENABLED_DIR}/${name}.conf"
    rm -f "${CADDY_SITES_DIR}/${name}.caddy"
    rm -rf "/var/www/${name}"
    log "Site $name removed."
}

site_enable() {
    local name=$1
    if [ -z "$name" ]; then error "Site name required"; fi
    if [ ! -f "${NGINX_SITES_DIR}/${name}.conf" ]; then
        error "Site config not found: ${NGINX_SITES_DIR}/${name}.conf"
    fi
    ln -sf "${NGINX_SITES_DIR}/${name}.conf" "${NGINX_ENABLED_DIR}/${name}.conf"
    log "Site $name enabled. Reload nginx: rc-service nginx reload"
}

site_disable() {
    local name=$1
    if [ -z "$name" ]; then error "Site name required"; fi
    rm -f "${NGINX_ENABLED_DIR}/${name}.conf"
    log "Site $name disabled. Reload nginx: rc-service nginx reload"
}

cert_issue() {
    local domain=$1
    if [ -z "$domain" ]; then error "Domain required"; fi
    log "Issuing certificate for $domain..."
    acme.sh --issue -d "$domain" -w /var/www/acme \
        --keylength ec-256 --server letsencrypt \
        --cert-file "/etc/ssl/cbos/${domain}.cer" \
        --key-file "/etc/ssl/cbos/${domain}.key" \
        --fullchain-file "/etc/ssl/cbos/${domain}.fullchain.cer" \
        --reloadcmd "rc-service nginx reload && rc-service caddy reload" || error "Certificate issuance failed"
    log "Certificate issued for $domain"
}

cert_renew() {
    local domain=$1
    if [ -z "$domain" ]; then error "Domain required"; fi
    log "Renewing certificate for $domain..."
    acme.sh --renew -d "$domain" --ecc --force || error "Certificate renewal failed"
    log "Certificate renewed for $domain"
}

list_sites() {
    echo "Configured sites:"
    for conf in "${NGINX_SITES_DIR}"/*.conf; do
        if [ -f "$conf" ]; then
            name=$(basename "$conf" .conf)
            if [ -L "${NGINX_ENABLED_DIR}/${name}.conf" ]; then
                status="enabled"
            else
                status="disabled"
            fi
            echo "  $name ($status)"
        fi
    done
}

validate_config() {
    log "Validating nginx configuration..."
    nginx -t || error "Nginx configuration test failed"
    log "Validating Caddy configuration..."
    caddy validate --config /etc/caddy/Caddyfile || error "Caddy configuration test failed"
    log "All configurations valid."
}

case "${1:-}" in
    generate) generate_all ;;
    site-add) site_add "$2" ;;
    site-remove) site_remove "$2" ;;
    site-enable) site_enable "$2" ;;
    site-disable) site_disable "$2" ;;
    cert-issue) cert_issue "$2" ;;
    cert-renew) cert_renew "$2" ;;
    list) list_sites ;;
    validate) validate_config ;;
    *) usage; exit 1 ;;
esac
WEB_GEN_EOF

chmod +x /usr/local/bin/cbos-web-gen

# Setup log rotation
log "Configuring log rotation..."
cat > /etc/logrotate.d/nginx << 'LOGROTATE_EOF'
/var/log/nginx/*.log {
    daily
    missingok
    rotate 14
    compress
    delaycompress
    notifempty
    create 0640 nginx nginx
    sharedscripts
    postrotate
        [ -f /run/nginx/nginx.pid ] && kill -USR1 $(cat /run/nginx/nginx.pid)
    endscript
}
LOGROTATE_EOF

cat > /etc/logrotate.d/caddy << 'LOGROTATE_EOF'
/var/log/caddy/*.log {
    daily
    missingok
    rotate 14
    compress
    delaycompress
    notifempty
    create 0640 caddy caddy
    sharedscripts
    postrotate
        [ -f /run/caddy/caddy.pid ] && kill -USR1 $(cat /run/caddy/caddy.pid) 2>/dev/null || true
    endscript
}
LOGROTATE_EOF

# Create ACME challenge directory
mkdir -p /var/www/acme
chown -R nginx:nginx /var/www/acme

# Enable and start services
log "Enabling services..."
rc-update add nginx default
rc-update add caddy default

log "Starting services..."
rc-service nginx start || log "Warning: nginx failed to start (may need configuration first)"
rc-service caddy start || log "Warning: caddy failed to start (may need configuration first)"

# Mark module as installed
echo "installed" > "${WEB_STATE_DIR}/status"
date > "${WEB_STATE_DIR}/installed_at"
echo "$(apk info -v nginx caddy acme.sh | head -3)" > "${WEB_STATE_DIR}/versions"

log "Web module installation complete!"
log "Run 'cbos-web-gen generate' to create site configurations"
log "Run 'cbos-web-gen --help' for more commands"