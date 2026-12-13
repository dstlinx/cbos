#!/bin/sh
# Web Module Status Script
# Outputs JSON status for web module

set -eu

CBOS_ROOT="${CBOS_ROOT:-/opt/cbos}"
MODULE_STATE_DIR="${CBOS_ROOT}/state/modules"
WEB_STATE_DIR="${MODULE_STATE_DIR}/web"
CONFIG_FILE="/etc/cbos/modules/web.yaml"
NGINX_SITES_DIR="/etc/nginx/sites-available"
NGINX_ENABLED_DIR="/etc/nginx/sites-enabled"
CADDY_SITES_DIR="/etc/cbos/web/sites-enabled"
SSL_DIR="/etc/ssl/cbos"

log() {
    echo "[web/status] $*" >&2
}

# Check if service is active
service_active() {
    rc-service "$1" status >/dev/null 2>&1
    echo $?
}

# Get service status
get_service_status() {
    local name=$1
    local active=$(service_active "$name")
    local enabled=0
    if [ -f "/etc/runlevels/default/$name" ] || rc-update show default | grep -q "^$name$"; then
        enabled=1
    fi
    echo "{\"name\": \"$name\", \"active\": $([ $active -eq 0 ] && echo true || echo false), \"enabled\": $([ $enabled -eq 1 ] && echo true || echo false)}"
}

# Get nginx version
get_nginx_version() {
    nginx -v 2>&1 | sed 's/nginx version: //' || echo "unknown"
}

# Get caddy version
get_caddy_version() {
    caddy version 2>&1 | head -1 | awk '{print $1}' || echo "unknown"
}

# Get acme.sh version
get_acme_version() {
    acme.sh --version 2>&1 | head -1 | awk '{print $1}' || echo "unknown"
}

# List configured sites
list_sites() {
    local sites_json="[]"

    if [ -d "$NGINX_SITES_DIR" ]; then
        for conf in "$NGINX_SITES_DIR"/*.conf; do
            if [ -f "$conf" ]; then
                name=$(basename "$conf" .conf)

                # Extract domain from config
                domain=$(grep -m1 "server_name" "$conf" 2>/dev/null | awk '{print $2}' | sed 's/;//' || echo "$name")

                # Check if enabled
                enabled=false
                if [ -L "$NGINX_ENABLED_DIR/$name.conf" ]; then
                    enabled=true
                fi

                # Determine type from config content
                site_type="unknown"
                if grep -q "proxy_pass" "$conf" 2>/dev/null; then
                    site_type="proxy"
                elif grep -q "fastcgi_pass" "$conf" 2>/dev/null; then
                    site_type="php"
                else
                    site_type="static"
                fi

                # Get root directory
                root=$(grep -m1 "root" "$conf" 2>/dev/null | awk '{print $2}' | sed 's/;//' || echo "/var/www/$name")

                # Check SSL cert
                ssl_cert="$SSL_DIR/$domain.cer"
                ssl_status="none"
                ssl_expiry=""
                if [ -f "$ssl_cert" ]; then
                    ssl_status="configured"
                    ssl_expiry=$(openssl x509 -in "$ssl_cert" -noout -enddate 2>/dev/null | cut -d= -f2 || echo "")
                fi

                site_json=$(cat <<EOF
{
    "name": "$name",
    "domain": "$domain",
    "type": "$site_type",
    "root": "$root",
    "enabled": $enabled,
    "ssl": {
        "status": "$ssl_status",
        "expiry": "$ssl_expiry"
    }
}
EOF
)

                if [ "$sites_json" = "[]" ]; then
                    sites_json="[$site_json]"
                else
                    sites_json=$(echo "$sites_json" | sed "s/\]$/, $site_json]/")
                fi
            fi
        done
    fi

    echo "$sites_json"
}

# List certificates
list_certificates() {
    local certs_json="[]"

    if [ -d "$SSL_DIR" ]; then
        for cert in "$SSL_DIR"/*.cer; do
            if [ -f "$cert" ]; then
                name=$(basename "$cert" .cer)
                if [ "$name" = "default" ]; then
                    continue
                fi

                expiry=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2 || echo "")
                issuer=$(openssl x509 -in "$cert" -noout -issuer 2>/dev/null | sed 's/issuer=//' || echo "")
                subject=$(openssl x509 -in "$cert" -noout -subject 2>/dev/null | sed 's/subject=//' || echo "")

                # Calculate days until expiry
                days_left=""
                if [ -n "$expiry" ]; then
                    expiry_epoch=$(date -d "$expiry" +%s 2>/dev/null || echo 0)
                    now_epoch=$(date +%s)
                    if [ "$expiry_epoch" -gt 0 ]; then
                        days_left=$(( (expiry_epoch - now_epoch) / 86400 ))
                    fi
                fi

                cert_json=$(cat <<EOF
{
    "domain": "$name",
    "expiry": "$expiry",
    "days_left": ${days_left:-null},
    "issuer": "$issuer",
    "subject": "$subject"
}
EOF
)

                if [ "$certs_json" = "[]" ]; then
                    certs_json="[$cert_json]"
                else
                    certs_json=$(echo "$certs_json" | sed "s/\]$/, $cert_json]/")
                fi
            fi
        done
    fi

    echo "$certs_json"
}

# Main status output
output_json() {
    local nginx_status=$(get_service_status "nginx")
    local caddy_status=$(get_service_status "caddy")
    local nginx_version=$(get_nginx_version)
    local caddy_version=$(get_caddy_version)
    local acme_version=$(get_acme_version)
    local sites=$(list_sites)
    local certificates=$(list_certificates)

    # Module install status
    local installed=false
    local installed_at=""
    local versions=""
    if [ -f "$WEB_STATE_DIR/status" ]; then
        installed=true
        installed_at=$(cat "$WEB_STATE_DIR/installed_at" 2>/dev/null || echo "")
        versions=$(cat "$WEB_STATE_DIR/versions" 2>/dev/null || echo "")
    fi

    cat <<EOF
{
    "module": "web",
    "installed": $installed,
    "installed_at": "$installed_at",
    "versions": "$versions",
    "services": {
        "nginx": $nginx_status,
        "caddy": $caddy_status
    },
    "software": {
        "nginx": "$nginx_version",
        "caddy": "$caddy_version",
        "acme_sh": "$acme_version"
    },
    "sites": $sites,
    "certificates": $certificates,
    "config_file": "$CONFIG_FILE",
    "directories": {
        "nginx_sites_available": "$NGINX_SITES_DIR",
        "nginx_sites_enabled": "$NGINX_ENABLED_DIR",
        "caddy_sites": "$CADDY_SITES_DIR",
        "ssl": "$SSL_DIR",
        "web_root": "/var/www",
        "acme_challenge": "/var/www/acme"
    }
}
EOF
}

output_json