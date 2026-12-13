#!/bin/bash
# Proxy Module Remover

set -euo pipefail

log() { echo "[PROXY] $*"; }

main() {
    log "Removing Proxy module..."

    # Stop and disable services
    for svc in danted tinyproxy adguard-home pihole; do
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
    done

    # Stop and remove containers
    podman stop adguard-home pihole 2>/dev/null || true
    podman rm -f adguard-home pihole 2>/dev/null || true

    # Remove firewall rules
    nft delete table inet cbos_proxy 2>/dev/null || true

    # Remove packages
    apk del --no-cache \
        dante-server \
        tinyproxy 2>/dev/null || true

    # Remove systemd services
    rm -f /etc/systemd/system/danted.service
    rm -f /etc/systemd/system/tinyproxy.service
    rm -f /etc/systemd/system/adguard-home.service
    rm -f /etc/systemd/system/pihole.service

    # Remove config directories (optional - keep for reinstall)
    # rm -rf /etc/danted /etc/tinyproxy /etc/adguardhome /etc/pihole
    # rm -rf /var/lib/adguardhome /var/lib/pihole
    # rm -rf /var/log/danted /var/log/tinyproxy

    # Remove installed marker
    rm -f /var/lib/cbos/modules/proxy/installed

    log "Proxy module removed"
}

main "$@"