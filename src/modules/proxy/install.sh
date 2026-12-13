#!/bin/bash
# Proxy Module Installer

set -euo pipefail

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="/etc/cbos/modules/proxy.yaml"

log() { echo "[PROXY] $*"; }

main() {
    log "Installing Proxy module..."

    # Install packages
    apk add --no-cache \
        dante-server \
        tinyproxy \
        iptables \
        iproute2 \
        podman \
        curl \
        jq

    # Create config directories
    mkdir -p /etc/danted /etc/tinyproxy /etc/adguardhome /etc/pihole
    mkdir -p /var/lib/adguardhome /var/lib/pihole
    mkdir -p /var/log/danted /var/log/tinyproxy

    # Generate default config
    generate_default_config

    # Setup Dante SOCKS5
    setup_dante

    # Setup TinyProxy HTTP
    setup_tinyproxy

    # Deploy AdGuard Home container
    setup_adguard_home

    # Deploy Pi-hole container
    setup_pihole

    # Firewall rules
    setup_firewall

    # Enable services
    systemctl enable danted 2>/dev/null || true
    systemctl enable tinyproxy 2>/dev/null || true

    # Mark installed
    mkdir -p /var/lib/cbos/modules/proxy
    touch /var/lib/cbos/modules/proxy/installed

    log "Proxy module installed successfully"
}

generate_default_config() {
    log "Generating default Proxy configuration..."

    cat > "$CONFIG_FILE" <<EOF
# Proxy Module Configuration
dante:
  enabled: true
  port: 1080
  interface: 0.0.0.0
  auth_method: username
  users: []
  # User example:
  # - username: proxyuser
  #   password: "changeme"
  acl:
    - name: "allow-all"
      src: "0.0.0.0/0"
      dst: "0.0.0.0/0"
      action: "allow"

tinyproxy:
  enabled: true
  port: 8888
  interface: 0.0.0.0
  auth:
    enabled: false
    users: []
    # - username: proxyuser
    #   password: "changeme"
  allow:
    - "127.0.0.1"
    - "10.0.0.0/8"
    - "172.16.0.0/12"
    - "192.168.0.0/16"
  upstream: ""
  # upstream: "http://upstream-proxy:3128"
  connect_port: 443
  max_clients: 100
  log_level: Info
  via_proxy_name: "cbos-proxy"

adguard_home:
  enabled: true
  container_image: "adguard/adguardhome:latest"
  http_port: 3000
  https_port: 443
  dns_port: 53
  dns_port_tcp: 53
  data_dir: /var/lib/adguardhome
  config_dir: /etc/adguardhome
  upstream_dns:
    - "1.1.1.1"
    - "1.0.0.1"
    - "8.8.8.8"
    - "8.8.4.4"
  bootstrap_dns:
    - "1.1.1.1"
    - "8.8.8.8"
  blocklists:
    - "https://raw.githubusercontent.com/AdguardTeam/AdGuardSDNSFilter/master/Filters/filter.txt"
    - "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt"
  safebrowsing: true
  safesearch: true
  parental_control: false
  admin_user: "admin"
  admin_password: "changeme"

pihole:
  enabled: true
  container_image: "pihole/pihole:latest"
  web_port: 8080
  dns_port: 53
  dns_port_tcp: 53
  data_dir: /var/lib/pihole
  config_dir: /etc/pihole
  upstream_dns:
    - "1.1.1.1"
    - "1.0.0.1"
  blocklists:
    - "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts"
    - "https://mirror1.malwaredomains.com/files/justdomains"
    - "https://raw.githubusercontent.com/PolishFiltersTeam/KADhosts/master/KADhosts.txt"
  dnssec: true
  conditional_forwarding: false
  admin_password: "changeme"
EOF
}

setup_dante() {
    log "Setting up Dante SOCKS5 server..."

    # Generate danted.conf
    cat > /etc/danted/danted.conf <<EOF
# Dante SOCKS5 Configuration
logoutput: syslog stderr /var/log/danted/danted.log
user.privileged: root
user.unprivileged: nobody

# The listening network interface or address.
internal: 0.0.0.0 port=1080
external: 0.0.0.0

# socks-rules determine who is allowed to use the proxy
socksmethod: username none
clientmethod: none

# client rules
client pass {
    from: 0.0.0.0/0 to: 0.0.0.0/0
    log: connect disconnect error
}

# socks rules
socks pass {
    from: 0.0.0.0/0 to: 0.0.0.0/0
    command: bind connect udpassociate
    log: connect disconnect error
    socksmethod: username
}

socks block {
    from: 0.0.0.0/0 to: 0.0.0.0/0
    log: connect error
}
EOF

    # Create systemd service
    cat > /etc/systemd/system/danted.service <<EOF
[Unit]
Description=Dante SOCKS5 Proxy
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/sbin/danted -f /etc/danted/danted.conf
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

    # Create proxy users file
    touch /etc/danted/users
    chmod 600 /etc/danted/users
}

setup_tinyproxy() {
    log "Setting up TinyProxy HTTP server..."

    cat > /etc/tinyproxy/tinyproxy.conf <<EOF
# TinyProxy Configuration
User tinyproxy
Group tinyproxy
Port 8888
Listen 0.0.0.0
Timeout 600
DefaultErrorFile "/usr/share/tinyproxy/default.html"
StatFile "/usr/share/tinyproxy/stats.html"
LogFile "/var/log/tinyproxy/tinyproxy.log"
LogLevel Info
PidFile "/var/run/tinyproxy/tinyproxy.pid"
MaxClients 100
MinSpareServers 5
MaxSpareServers 20
StartServers 10
MaxRequestsPerChild 0
Allow 127.0.0.1
Allow 10.0.0.0/8
Allow 172.16.0.0/12
Allow 192.168.0.0/16
ViaProxyName "cbos-proxy"
ConnectPort 443
ConnectPort 563
EOF

    # Create tinyproxy user
    adduser -D -H -s /bin/false tinyproxy 2>/dev/null || true

    # Create systemd service
    cat > /etc/systemd/system/tinyproxy.service <<EOF
[Unit]
Description=TinyProxy HTTP/HTTPS Proxy
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/tinyproxy -d -c /etc/tinyproxy/tinyproxy.conf
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
}

setup_adguard_home() {
    log "Setting up AdGuard Home container..."

    # Create AdGuard Home config
    cat > /etc/adguardhome/AdGuardHome.yaml <<EOF
bind_host: 0.0.0.0
bind_port: 3000
bind_port_https: 443
dns:
  bind_hosts:
    - 0.0.0.0
  port: 53
  port_tcp: 53
  protection_enabled: true
  blocking_mode: default
  blocking_ipv4: ""
  blocking_ipv6: ""
  blocked_response_ttl: 10
  ratelimit: 20
  ratelimit_subnet_len_ipv4: 24
  ratelimit_subnet_len_ipv6: 56
  ratelimit_whitelist: []
  refuse_any: true
  upstream_dns:
    - 1.1.1.1
    - 1.0.0.1
    - 8.8.8.8
    - 8.8.4.4
  upstream_dns_file: ""
  bootstrap_dns:
    - 1.1.1.1
    - 8.8.8.8
  all_servers: false
  fastest_addr: false
  allowed_clients: []
  disallowed_clients: []
  blocked_hosts: []
  parental_sensitivity: 0
  parental_enabled: false
  safesearch_enabled: true
  safebrowsing_enabled: true
  safebrowsing_cache_size: 1048576
  cache_size: 4194304
  cache_ttl_min: 0
  cache_ttl_max: 0
  cache_optimistic: false
  bogus_nxdomain: []
  aaaa_disabled: false
  enable_dnssec: true
  edns_client_subnet: false
  max_goroutines: 300
  handle_ddr: true
  ipset: []
  local_domain_name: lan
  resolve_clients: true
  use_private_ptr_resolvers: true
  local_ptr_upstreams: []
tls:
  enabled: false
  server_name: ""
  force_https: false
  cert_path: ""
  key_path: ""
  allow_insecure: false
filters:
  - enabled: true
    url: https://raw.githubusercontent.com/AdguardTeam/AdGuardSDNSFilter/master/Filters/filter.txt
    name: AdGuard SDNS Filter
    id: 1
  - enabled: true
    url: https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt
    name: hagezi Pro
    id: 2
whitelist_filters: []
user_rules: []
dhcp:
  enabled: false
clients:
  - name: default
    ids: []
    tags: []
    use_global_settings: true
    parental_sensitivity: 0
    parental_enabled: false
    safesearch_enabled: true
    safebrowsing_enabled: true
    allowed_clients: []
    disallowed_clients: []
    blocked_hosts: []
    whitelist_filters: []
    user_rules: []
EOF

    # Create systemd service for podman container
    cat > /etc/systemd/system/adguard-home.service <<EOF
[Unit]
Description=AdGuard Home DNS Filtering
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f adguard-home
ExecStart=/usr/bin/podman run --rm --name adguard-home \
    --network host \
    -v /etc/adguardhome:/opt/adguardhome/conf \
    -v /var/lib/adguardhome:/opt/adguardhome/work \
    adguard/adguardhome:latest
Restart=on-failure
RestartSec=10
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
}

setup_pihole() {
    log "Setting up Pi-hole container..."

    # Create Pi-hole config
    mkdir -p /etc/pihole
    cat > /etc/pihole/setupVars.conf <<EOF
PIHOLE_INTERFACE=eth0
IPV4_ADDRESS=192.168.1.1/24
IPV6_ADDRESS=
PIHOLE_DNS_1=1.1.1.1
PIHOLE_DNS_2=1.0.0.1
QUERY_LOGGING=true
INSTALL_WEB_INTERFACE=true
INSTALL_WEB_SERVER=true
LIGHTTPD_ENABLED=true
BLOCKING_ENABLED=true
DNSMASQ_LISTENING=local
DNSSEC=true
CONDITIONAL_FORWARDING=false
EOF

    # Create systemd service for podman container
    cat > /etc/systemd/system/pihole.service <<EOF
[Unit]
Description=Pi-hole DNS Filtering
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStartPre=-/usr/bin/podman rm -f pihole
ExecStart=/usr/bin/podman run --rm --name pihole \
    --network host \
    -v /etc/pihole:/etc/pihole \
    -v /var/lib/pihole:/var/lib/pihole \
    -e TZ=UTC \
    -e WEBPASSWORD=changeme \
    -e DNS1=1.1.1.1 \
    -e DNS2=1.0.0.1 \
    pihole/pihole:latest
Restart=on-failure
RestartSec=10
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
}

setup_firewall() {
    log "Setting up firewall rules..."

    cat > /etc/cbos/modules/proxy/firewall.nft <<EOF
# Proxy firewall rules
table inet cbos_proxy {
    chain input {
        type filter hook input priority 10; policy accept;
        tcp dport 1080 ct state new accept comment "Dante SOCKS5"
        tcp dport 8888 ct state new accept comment "TinyProxy HTTP"
        udp dport 53 ct state new accept comment "DNS UDP"
        tcp dport 53 ct state new accept comment "DNS TCP"
        tcp dport 80 ct state new accept comment "Web UI HTTP"
        tcp dport 443 ct state new accept comment "Web UI HTTPS"
        tcp dport 3000 ct state new accept comment "AdGuard Home"
        tcp dport 8080 ct state new accept comment "Pi-hole Web UI"
    }
    chain forward {
        type filter hook forward priority 10; policy accept;
        iifname "docker*" accept comment "Container forward"
        iifname "podman*" accept comment "Podman forward"
    }
}
EOF
}

main "$@"