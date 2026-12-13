#!/bin/bash
# VPN Module Configuration Generator

set -euo pipefail

CONFIG_FILE="/etc/cbos/modules/vpn.yaml"

log() { echo "[VPN] $*"; }

main() {
    log "Generating VPN configuration from $CONFIG_FILE..."

    [ -f "$CONFIG_FILE" ] || { log "Config not found, skipping"; return 0; }

    # Parse config (simplified - in production use yq)
    WG_ENABLED=$(grep 'enabled:' "$CONFIG_FILE" | head -1 | awk '{print $2}')

    # Generate WireGuard config if enabled
    if [ "$WG_ENABLED" = "true" ]; then
        generate_wireguard_config
    fi

    # Generate OpenVPN config if enabled
    # Generate Tailscale config if enabled
    # Generate Headscale config if enabled

    log "VPN configuration generated"
}

generate_wireguard_config() {
    log "Generating WireGuard config..."

    # Extract config values (simplified)
    WG_PORT=$(grep 'port:' "$CONFIG_FILE" | head -1 | awk '{print $2}')
    WG_ADDRESS=$(grep 'address:' "$CONFIG_FILE" | head -1 | awk '{print $2}')
    WG_DNS=$(grep 'dns:' "$CONFIG_FILE" | head -1 | awk '{print $2}')
    PRIVATE_KEY=$(cat /etc/wireguard/server_private.key)

    # Start with template
    cat /etc/wireguard/wg0.conf.template | \
        sed "s|\${PRIVATE_KEY}|$PRIVATE_KEY|" | \
        sed "s|\${ADDRESS}|$WG_ADDRESS|" | \
        sed "s|\${PORT}|$WG_PORT|" > /etc/wireguard/wg0.conf

    # Add peers from config (would parse YAML array)
    # For now, placeholder

    chmod 600 /etc/wireguard/wg0.conf
}

# Subcommands for CLI integration
case "${1:-}" in
    peer-add)
        PEER_NAME="${2:-}"
        PEER_PUBKEY="${3:-}"
        PEER_ALLOWED="${4:-}"
        PEER_ENDPOINT="${5:-}"

        [ -z "$PEER_NAME" ] && { echo "Usage: $0 peer-add <name> <public_key> <allowed_ips> [endpoint]"; exit 1; }

        log "Adding WireGuard peer: $PEER_NAME"

        # Add to wg0.conf
        cat >> /etc/wireguard/wg0.conf <<EOF

[Peer]
# $PEER_NAME
PublicKey = $PEER_PUBKEY
AllowedIPs = $PEER_ALLOWED
EOF
        [ -n "$PEER_ENDPOINT" ] && echo "Endpoint = $PEER_ENDPOINT" >> /etc/wireguard/wg0.conf

        # Apply if running
        if systemctl is-active --quiet wg-quick@wg0; then
            wg set wg0 peer "$PEER_PUBKEY" allowed-ips "$PEER_ALLOWED" 2>/dev/null || true
            [ -n "$PEER_ENDPOINT" ] && wg set wg0 peer "$PEER_PUBKEY" endpoint "$PEER_ENDPOINT" 2>/dev/null || true
        fi

        success "Peer added: $PEER_NAME"
        ;;
    peer-remove)
        PEER_PUBKEY="${2:-}"
        [ -z "$PEER_PUBKEY" ] && { echo "Usage: $0 peer-remove <public_key>"; exit 1; }

        log "Removing WireGuard peer: $PEER_PUBKEY"

        # Remove from config (simplified - would need proper parsing)
        wg set wg0 peer "$PEER_PUBKEY" remove 2>/dev/null || true

        success "Peer removed"
        ;;
    peer-list)
        wg show wg0 peers 2>/dev/null | while read -r peer; do
            wg show wg0 allowed-ips "$peer" 2>/dev/null | awk -v p="$peer" '{print p " " $0}'
        done
        ;;
    client-config)
        # Generate client config for WireGuard/OpenVPN
        CLIENT_NAME="${2:-client1}"
        SERVER_PUBKEY=$(cat /etc/wireguard/server_public.key 2>/dev/null)
        SERVER_ENDPOINT="${3:-auto}"

        if [ "$SERVER_ENDPOINT" = "auto" ]; then
            SERVER_ENDPOINT=$(curl -s ifconfig.me 2>/dev/null || hostname -I | awk '{print $1}'):51820
        fi

        # Generate client keys
        CLIENT_PRIV=$(wg genkey)
        CLIENT_PUB=$(echo "$CLIENT_PRIV" | wg pubkey)

        cat <<EOF
# WireGuard Client Config for $CLIENT_NAME
[Interface]
PrivateKey = $CLIENT_PRIV
Address = 10.10.10.2/24
DNS = 1.1.1.1

[Peer]
PublicKey = $SERVER_PUBKEY
Endpoint = $SERVER_ENDPOINT
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF

        # Add peer to server
        $0 peer-add "$CLIENT_NAME" "$CLIENT_PUB" "10.10.10.2/32"
        ;;
    *)
        main
        ;;
esac