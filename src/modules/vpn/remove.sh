#!/bin/bash
# VPN Module Remover

set -euo pipefail

log() { echo "[VPN] $*"; }

main() {
    log "Removing VPN module..."

    # Stop and disable services
    for svc in wg-quick@wg0 openvpn@server tailscaled headscale; do
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
    done

    # Remove firewall rules
    nft delete table inet cbos_vpn 2>/dev/null || true

    # Remove packages (keep config for potential reinstall)
    apk del --no-cache \
        wireguard-tools \
        openvpn \
        easy-rsa \
        tailscale 2>/dev/null || true

    # Remove Headscale binary
    rm -f /usr/local/bin/headscale

    # Remove systemd service
    rm -f /etc/systemd/system/headscale.service
    rm -rf /etc/systemd/system/tailscaled.service.d

    # Remove headscale user
    deluser headscale 2>/dev/null || true

    # Remove config (optional - keep for reinstall)
    # rm -rf /etc/wireguard /etc/openvpn /etc/headscale /var/lib/headscale

    # Remove installed marker
    rm -f /var/lib/cbos/modules/vpn/installed

    log "VPN module removed"
}

main "$@"