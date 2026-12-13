#!/bin/bash
# VPN Module Installer

set -euo pipefail

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="/etc/cbos/modules/vpn.yaml"

log() { echo "[VPN] $*"; }

main() {
    log "Installing VPN module..."

    # Install packages
    apk add --no-cache \
        wireguard-tools \
        openvpn \
        easy-rsa \
        iptables \
        iproute2 \
        resolvconf

    # Tailscale (from testing repo or binary)
    if ! command -v tailscale >/dev/null 2>&1; then
        log "Installing Tailscale..."
        curl -fsSL https://pkgs.tailscale.com/stable/alpine/$(cat /etc/alpine-release | cut -d. -f1,2)/tailscale-$(uname -m).apk -o /tmp/tailscale.apk
        apk add --allow-untrusted /tmp/tailscale.apk
        rm /tmp/tailscale.apk
    fi

    # Headscale (binary)
    if ! command -v headscale >/dev/null 2>&1; then
        log "Installing Headscale..."
        ARCH=$(uname -m)
        case "$ARCH" in
            x86_64) HS_ARCH="amd64" ;;
            aarch64) HS_ARCH="arm64" ;;
            *) HS_ARCH="amd64" ;;
        esac
        curl -fsSL "https://github.com/juanfont/headscale/releases/latest/download/headscale_${HS_ARCH}.tar.gz" | tar -xz -C /usr/local/bin headscale
        chmod +x /usr/local/bin/headscale
    fi

    # Create config directory
    mkdir -p /etc/wireguard /etc/openvpn/server /etc/headscale /var/lib/headscale

    # Generate default VPN config
    generate_default_config

    # Setup WireGuard
    setup_wireguard

    # Setup OpenVPN
    setup_openvpn

    # Setup Tailscale
    setup_tailscale

    # Setup Headscale
    setup_headscale

    # Firewall rules
    setup_firewall

    # Enable services
    systemctl enable wg-quick@wg0 2>/dev/null || true
    systemctl enable openvpn@server 2>/dev/null || true
    systemctl enable tailscaled 2>/dev/null || true
    systemctl enable headscale 2>/dev/null || true

    # Mark installed
    mkdir -p /var/lib/cbos/modules/vpn
    touch /var/lib/cbos/modules/vpn/installed

    log "VPN module installed successfully"
}

generate_default_config() {
    log "Generating default VPN configuration..."

    cat > "$CONFIG_FILE" <<EOF
# VPN Module Configuration
wireguard:
  enabled: false
  interface: wg0
  port: 51820
  address: 10.10.10.1/24
  dns: 1.1.1.1
  peers: []
  # Peer example:
  # - name: laptop
  #   public_key: <base64-key>
  #   allowed_ips: 10.10.10.2/32
  #   endpoint: 203.0.113.1:51820

openvpn:
  enabled: false
  port: 1194
  protocol: udp
  network: 10.8.0.0/24
  dns: 1.1.1.1
  cipher: AES-256-GCM
  auth: SHA256
  tls_version: 1.3
  clients: []

tailscale:
  enabled: false
  auth_key: ""  # Set to enable auto-join
  hostname: ""
  accept_routes: true
  accept_dns: true
  exit_node: false

headscale:
  enabled: false
  listen_addr: 0.0.0.0:8080
  grpc_listen_addr: 0.0.0.0:50443
  metrics_listen_addr: 0.0.0.0:9090
  database: /var/lib/headscale/db.sqlite
  tls_letsencrypt: false
  tls_cert_path: ""
  tls_key_path: ""
  namespaces:
    - default
  dns_config:
    override_local_dns: true
    nameservers:
      - 1.1.1.1
      - 1.0.0.1
  derp:
    server:
      enabled: false
    urls:
      - https://controlplane.tailscale.com/derpmap/default
EOF
}

setup_wireguard() {
    log "Setting up WireGuard..."

    # Generate server keys if not exist
    if [ ! -f /etc/wireguard/server_private.key ]; then
        wg genkey | tee /etc/wireguard/server_private.key | wg pubkey > /etc/wireguard/server_public.key
        chmod 600 /etc/wireguard/server_private.key
    fi

    # Create wg-quick config template
    cat > /etc/wireguard/wg0.conf.template <<EOF
[Interface]
PrivateKey = \${PRIVATE_KEY}
Address = \${ADDRESS}
ListenPort = \${PORT}
PostUp = iptables -A FORWARD -i %i -j ACCEPT; iptables -A FORWARD -o %i -j ACCEPT; iptables -t nat -A POSTROUTING -o \$(ip route show default | awk '/default/ {print $5}') -j MASQUERADE
PostDown = iptables -D FORWARD -i %i -j ACCEPT; iptables -D FORWARD -o %i -j ACCEPT; iptables -t nat -D POSTROUTING -o \$(ip route show default | awk '/default/ {print $5}') -j MASQUERADE

# Peers will be added by cbos vpn peer add
EOF
}

setup_openvpn() {
    log "Setting up OpenVPN..."

    # Initialize PKI
    if [ ! -f /etc/openvpn/server/ca.crt ]; then
        mkdir -p /etc/openvpn/server/easy-rsa
        cd /etc/openvpn/server/easy-rsa
        cp -r /usr/share/easy-rsa/* . 2>/dev/null || true
        ./easyrsa init-pki
        echo "cbos-ca" | ./easyrsa build-ca nopass
        ./easyrsa gen-dh
        ./easyrsa build-server-full server nopass
        ./easyrsa build-client-full client1 nopass
        openvpn --genkey --secret ta.key
        cp pki/ca.crt pki/issued/server.crt pki/private/server.key pki/dh.pem ta.key /etc/openvpn/server/
    fi

    # Server config
    cat > /etc/openvpn/server/server.conf <<EOF
port 1194
proto udp
dev tun
ca ca.crt
cert server.crt
key server.key
dh dh.pem
tls-auth ta.key 0
cipher AES-256-GCM
auth SHA256
tls-version-min 1.3
server 10.8.0.0 255.255.255.0
ifconfig-pool-persist ipp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
push "dhcp-option DNS 1.0.0.1"
keepalive 10 120
user nobody
group nobody
persist-key
persist-tun
status /var/log/openvpn-status.log
verb 3
explicit-exit-notify 1
EOF
}

setup_tailscale() {
    log "Setting up Tailscale..."

    # Create systemd override for custom flags
    mkdir -p /etc/systemd/system/tailscaled.service.d
    cat > /etc/systemd/system/tailscaled.service.d/cbos.conf <<EOF
[Service]
ExecStart=
ExecStart=/usr/bin/tailscaled --state=/var/lib/tailscale/tailscaled.state --socket=/var/run/tailscale/tailscaled.sock --port=41641
EOF
}

setup_headscale() {
    log "Setting up Headscale..."

    # Generate config
    cat > /etc/headscale/config.yaml <<EOF
server_url: https://headscale.example.com
listen_addr: 0.0.0.0:8080
grpc_listen_addr: 0.0.0.0:50443
metrics_listen_addr: 0.0.0.0:9090
database:
  type: sqlite3
  path: /var/lib/headscale/db.sqlite
tls:
  letsencrypt: false
  cert_path: ""
  key_path: ""
namespaces:
  - default
dns_config:
  override_local_dns: true
  nameservers:
    - 1.1.1.1
    - 1.0.0.1
derp:
  server:
    enabled: false
  urls:
    - https://controlplane.tailscale.com/derpmap/default
log:
  format: json
  level: info
EOF

    # Systemd service
    cat > /etc/systemd/system/headscale.service <<EOF
[Unit]
Description=Headscale Tailscale Control Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=headscale
Group=headscale
ExecStart=/usr/local/bin/headscale serve
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

    # Create headscale user
    adduser -D -H -s /bin/false headscale 2>/dev/null || true
    chown -R headscale:headscale /var/lib/headscale /etc/headscale
}

setup_firewall() {
    log "Setting up firewall rules..."

    # These will be applied by the firewall module or manually
    cat > /etc/cbos/modules/vpn/firewall.nft <<EOF
# VPN firewall rules
table inet cbos_vpn {
    chain input {
        type filter hook input priority 10; policy accept;
        udp dport 51820 ct state new accept comment "WireGuard"
        udp dport 1194 ct state new accept comment "OpenVPN"
        tcp dport 41641 ct state new accept comment "Tailscale"
        tcp dport 8080 ct state new accept comment "Headscale API"
        tcp dport 50443 ct state new accept comment "Headscale gRPC"
    }
    chain forward {
        type filter hook forward priority 10; policy accept;
        iifname "wg+" accept comment "WireGuard forward"
        iifname "tun+" accept comment "OpenVPN forward"
        iifname "tailscale+" accept comment "Tailscale forward"
    }
}
EOF
}

main "$@"