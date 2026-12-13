#!/bin/sh
# Web Module Remove Script
# Cleanly removes nginx, caddy, acme.sh and all configurations

set -eu

CBOS_ROOT="${CBOS_ROOT:-/opt/cbos}"
MODULE_STATE_DIR="${CBOS_ROOT}/state/modules"
WEB_STATE_DIR="${MODULE_STATE_DIR}/web"

log() {
    echo "[web/remove] $*"
}

error() {
    echo "[web/remove ERROR] $*" >&2
    exit 1
}

# Check if running as root
if [ "$(id -u)" -ne 0 ]; then
    error "This script must be run as root"
fi

log "Removing web module..."

# Stop and disable services
log "Stopping services..."
rc-service nginx stop 2>/dev/null || true
rc-service caddy stop 2>/dev/null || true

log "Disabling services..."
rc-update del nginx default 2>/dev/null || true
rc-update del caddy default 2>/dev/null || true

# Remove packages
log "Removing packages..."
apk del --no-cache nginx caddy acme.sh 2>/dev/null || true

# Remove configuration files
log "Removing configuration files..."
rm -rf /etc/nginx
rm -rf /etc/caddy
rm -rf /etc/cbos/web
rm -rf /etc/ssl/cbos
rm -rf /var/www
rm -rf /var/log/nginx
rm -rf /var/log/caddy
rm -f /usr/local/bin/cbos-web-gen
rm -f /etc/logrotate.d/nginx
rm -f /etc/logrotate.d/caddy

# Remove acme.sh data
rm -rf /root/.acme.sh 2>/dev/null || true
rm -rf /home/*/.acme.sh 2>/dev/null || true

# Remove state directory
log "Removing module state..."
rm -rf "${WEB_STATE_DIR}"

log "Web module removal complete!"