#!/bin/bash
# VPN Module Status Check

set -euo pipefail

output_json() {
    local wg_active=false
    local ovpn_active=false
    local ts_active=false
    local hs_active=false
    local wg_peers=0
    local ovpn_clients=0

    # WireGuard
    if systemctl is-active --quiet wg-quick@wg0 2>/dev/null; then
        wg_active=true
        wg_peers=$(wg show wg0 peers 2>/dev/null | wc -l)
    fi

    # OpenVPN
    if systemctl is-active --quiet openvpn@server 2>/dev/null; then
        ovpn_active=true
        ovpn_clients=$(cat /var/log/openvpn-status.log 2>/dev/null | grep -c "CLIENT_LIST" || echo 0)
    fi

    # Tailscale
    if systemctl is-active --quiet tailscaled 2>/dev/null; then
        ts_active=true
    fi

    # Headscale
    if systemctl is-active --quiet headscale 2>/dev/null; then
        hs_active=true
    fi

    cat <<EOF
{
    "wireguard": {
        "active": $wg_active,
        "peers": $wg_peers,
        "interface": "wg0"
    },
    "openvpn": {
        "active": $ovpn_active,
        "clients": $ovpn_clients
    },
    "tailscale": {
        "active": $ts_active
    },
    "headscale": {
        "active": $hs_active
    }
}
EOF
}

case "${1:-json}" in
    json) output_json ;;
    wireguard)
        systemctl is-active --quiet wg-quick@wg0 && echo "active" || echo "inactive"
        ;;
    openvpn)
        systemctl is-active --quiet openvpn@server && echo "active" || echo "inactive"
        ;;
    tailscale)
        systemctl is-active --quiet tailscaled && echo "active" || echo "inactive"
        ;;
    headscale)
        systemctl is-active --quiet headscale && echo "active" || echo "inactive"
        ;;
    *) output_json ;;
esac