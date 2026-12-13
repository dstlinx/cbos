#!/bin/bash
# Security Module Configuration Generator

set -euo pipefail

CONFIG_FILE="/etc/cbos/modules/security.yaml"
LOG_TAG="[SECURITY-CONFIG]"

log() { echo "$LOG_TAG $*"; }

usage() {
    cat <<EOF
Usage: $0 <command> [options]

Commands:
    generate              Generate all security configurations from $CONFIG_FILE
    firewall-add <rule>   Add nftables rule (format: table:chain:rule)
    firewall-remove <rule> Remove nftables rule
    fail2ban-reload       Reload fail2ban configuration
    audit-reload          Reload auditd rules
    ssh-reload            Reload SSH configuration
    validate              Validate current configuration
    help                  Show this help
EOF
}

parse_yaml() {
    local file="$1"
    if command -v yq >/dev/null 2>&1; then
        yq -o=json "$file" 2>/dev/null
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "
import yaml, json, sys
try:
    with open('$file') as f:
        data = yaml.safe_load(f)
    print(json.dumps(data))
except Exception as e:
    print('{}')
"
    else
        echo "{}"
    fi
}

generate_configs() {
    log "Generating security configurations..."

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log "Config file not found, creating defaults"
        create_default_config
    fi

    local config
    config=$(parse_yaml "$CONFIG_FILE")

    # Generate fail2ban config
    generate_fail2ban "$config"

    # Generate auditd rules
    generate_auditd "$config"

    # Generate SSH hardening
    generate_ssh "$config"

    # Generate firewall
    generate_firewall "$config"

    # Generate AIDE config
    generate_aide "$config"

    log "Configuration generation complete"
}

create_default_config() {
    mkdir -p "$(dirname "$CONFIG_FILE")"
    cat > "$CONFIG_FILE" <<EOF
# CBOS Security Module Configuration

fail2ban:
  enabled: true
  bantime: "1h"
  findtime: "10m"
  maxretry: 5
  ignoreip:
    - "127.0.0.1/8"
    - "::1"
  jails:
    sshd:
      enabled: true
      maxretry: 3
      port: "ssh"
    nginx-http-auth:
      enabled: true
      port: "http,https"
    cbos-dashboard:
      enabled: true
      port: "8443"
      maxretry: 5
    recidive:
      enabled: true
      bantime: "1w"
      findtime: "1d"
      maxretry: 3

auditd:
  enabled: true
  rules:
    - "-w /etc/passwd -p wa -k identity"
    - "-w /etc/group -p wa -k identity"
    - "-w /etc/shadow -p wa -k identity"
    - "-w /etc/sudoers -p wa -k identity"
    - "-w /etc/ssh/sshd_config -p wa -k ssh"
    - "-w /etc/cbos -p wa -k cbos-config"
    - "-w /usr/lib/cbos/modules -p wa -k modules"

ssh:
  enabled: true
  port: 22
  permit_root_login: "prohibit-password"
  password_authentication: false
  pubkey_authentication: true
  max_auth_tries: 3
  max_sessions: 4
  client_alive_interval: 300
  client_alive_count_max: 2
  login_grace_time: 30
  allow_tcp_forwarding: false
  x11_forwarding: false
  banner: "/etc/issue.net"

firewall:
  enabled: true
  default_input_policy: "drop"
  default_forward_policy: "drop"
  default_output_policy: "accept"
  allowed_input:
    - "tcp dport 22 ct state new limit rate 3/minute accept"
    - "tcp dport 8443 ct state new accept"
    - "udp dport 68 accept"
    - "udp dport 5353 accept"
  allowed_networks: []

aide:
  enabled: true
  check_interval: "daily"
  databases:
    - path: "/bin"
      rule: "FIPSR"
    - path: "/sbin"
      rule: "FIPSR"
    - path: "/usr/bin"
      rule: "FIPSR"
    - path: "/usr/sbin"
      rule: "FIPSR"
    - path: "/etc"
      rule: "NORMAL"
      exclude:
        - "/etc/mtab"
        - "/etc/.*~"
        - "/etc/ssh/ssh_host_.*_key"
    - path: "/etc/cbos"
      rule: "LSPP"
    - path: "/var/log"
      rule: "LOG"

rkhunter:
  enabled: true
  scan_interval: "weekly"
  update_on_start: true

logwatch:
  enabled: true
  report_interval: "daily"
  detail: "Med"
  services:
    - "All"
    - "-zz-disk_space"
    - "-zz-network"
    - "-zz-mail"
EOF
}

generate_fail2ban() {
    local config="$1"
    local enabled
    enabled=$(echo "$config" | jq -r '.fail2ban.enabled // true' 2>/dev/null)

    if [[ "$enabled" != "true" ]]; then
        log "fail2ban disabled in config"
        return
    fi

    local bantime findtime maxretry ignoreip
    bantime=$(echo "$config" | jq -r '.fail2ban.bantime // "1h"' 2>/dev/null)
    findtime=$(echo "$config" | jq -r '.fail2ban.findtime // "10m"' 2>/dev/null)
    maxretry=$(echo "$config" | jq -r '.fail2ban.maxretry // 5' 2>/dev/null)
    ignoreip=$(echo "$config" | jq -r '.fail2ban.ignoreip // ["127.0.0.1/8", "::1"] | join(" ")' 2>/dev/null)

    mkdir -p /etc/fail2ban/jail.d

    cat > /etc/fail2ban/jail.d/cbos.conf <<EOF
[DEFAULT]
bantime = $bantime
findtime = $findtime
maxretry = $maxretry
backend = systemd
banaction = nftables-multiport
ignoreip = $ignoreip

EOF

    # Generate jails from config
    echo "$config" | jq -c '.fail2ban.jails // {} | to_entries[]' 2>/dev/null | while IFS= read -r jail; do
        local name enabled port filter logpath maxretry
        name=$(echo "$jail" | jq -r '.key')
        enabled=$(echo "$jail" | jq -r '.value.enabled // true')
        port=$(echo "$jail" | jq -r '.value.port // "ssh"')
        filter=$(echo "$jail" | jq -r '.value.filter // "'$name'"')
        logpath=$(echo "$jail" | jq -r '.value.logpath // ""')
        maxretry=$(echo "$jail" | jq -r '.value.maxretry // 5')

        if [[ "$enabled" == "true" ]]; then
            cat >> /etc/fail2ban/jail.d/cbos.conf <<EOF
[$name]
enabled = true
port = $port
filter = $filter
EOF
            if [[ -n "$logpath" ]]; then
                echo "logpath = $logpath" >> /etc/fail2ban/jail.d/cbos.conf
            fi
            echo "maxretry = $maxretry" >> /etc/fail2ban/jail.d/cbos.conf
            echo "" >> /etc/fail2ban/jail.d/cbos.conf
        fi
    done

    # Ensure custom filter exists
    if [[ ! -f /etc/fail2ban/filter.d/cbos-dashboard.conf ]]; then
        cat > /etc/fail2ban/filter.d/cbos-dashboard.conf <<EOF
[Definition]
failregex = ^.*Failed login for <HOST>.*$
            ^.*Invalid token from <HOST>.*$
ignoreregex =
EOF
    fi
}

generate_auditd() {
    local config="$1"
    local enabled
    enabled=$(echo "$config" | jq -r '.auditd.enabled // true' 2>/dev/null)

    if [[ "$enabled" != "true" ]]; then
        log "auditd disabled in config"
        return
    fi

    cat > /etc/audit/rules.d/cbos.rules <<EOF
# CBOS Audit Rules (generated)
-D
-b 8192
-f 1

EOF

    echo "$config" | jq -c '.auditd.rules[]?' 2>/dev/null | while IFS= read -r rule; do
        rule=$(echo "$rule" | sed 's/^"//; s/"$//')
        echo "$rule" >> /etc/audit/rules.d/cbos.rules
    done

    echo "-e 2" >> /etc/audit/rules.d/cbos.rules
}

generate_ssh() {
    local config="$1"
    local enabled
    enabled=$(echo "$config" | jq -r '.ssh.enabled // true' 2>/dev/null)

    if [[ "$enabled" != "true" ]]; then
        log "SSH hardening disabled in config"
        return
    fi

    local port permit_root password_auth pubkey_auth max_tries max_sessions
    local client_alive_interval client_alive_count login_grace
    local allow_tcp x11_forwarding banner

    port=$(echo "$config" | jq -r '.ssh.port // 22' 2>/dev/null)
    permit_root=$(echo "$config" | jq -r '.ssh.permit_root_login // "prohibit-password"' 2>/dev/null)
    password_auth=$(echo "$config" | jq -r '.ssh.password_authentication // false' 2>/dev/null)
    pubkey_auth=$(echo "$config" | jq -r '.ssh.pubkey_authentication // true' 2>/dev/null)
    max_tries=$(echo "$config" | jq -r '.ssh.max_auth_tries // 3' 2>/dev/null)
    max_sessions=$(echo "$config" | jq -r '.ssh.max_sessions // 4' 2>/dev/null)
    client_alive_interval=$(echo "$config" | jq -r '.ssh.client_alive_interval // 300' 2>/dev/null)
    client_alive_count=$(echo "$config" | jq -r '.ssh.client_alive_count_max // 2' 2>/dev/null)
    login_grace=$(echo "$config" | jq -r '.ssh.login_grace_time // 30' 2>/dev/null)
    allow_tcp=$(echo "$config" | jq -r '.ssh.allow_tcp_forwarding // false' 2>/dev/null)
    x11_forwarding=$(echo "$config" | jq -r '.ssh.x11_forwarding // false' 2>/dev/null)
    banner=$(echo "$config" | jq -r '.ssh.banner // "/etc/issue.net"' 2>/dev/null)

    cat > /etc/ssh/sshd_config.d/99-cbos-hardening.conf <<EOF
# CBOS SSH Hardening (generated)
Protocol 2
Port $port
AddressFamily any
ListenAddress 0.0.0.0
ListenAddress ::

# Authentication
PermitRootLogin $permit_root
PubkeyAuthentication $pubkey_auth
PasswordAuthentication $password_auth
PermitEmptyPasswords no
ChallengeResponseAuthentication no
UsePAM yes
AuthenticationMethods publickey

# Crypto
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr
MACs hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com,umac-128-etm@openssh.com
KexAlgorithms curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group-exchange-sha256
HostKeyAlgorithms ssh-ed25519-cert-v01@openssh.com,rsa-sha2-512-cert-v01@openssh.com,ssh-ed25519,rsa-sha2-512

# Session
ClientAliveInterval $client_alive_interval
ClientAliveCountMax $client_alive_count
MaxAuthTries $max_tries
MaxSessions $max_sessions
LoginGraceTime $login_grace
Banner $banner

# Forwarding
AllowAgentForwarding no
AllowTcpForwarding $allow_tcp
GatewayPorts no
PermitTunnel no
X11Forwarding $x11_forwarding

# Logging
SyslogFacility AUTH
LogLevel VERBOSE

# Security
StrictModes yes
IgnoreRhosts yes
HostbasedAuthentication no
PrintMotd no
PrintLastLog yes
TCPKeepAlive yes
Compression delayed
UseDNS no
EOF
}

generate_firewall() {
    local config="$1"
    local enabled
    enabled=$(echo "$config" | jq -r '.firewall.enabled // true' 2>/dev/null)

    if [[ "$enabled" != "true" ]]; then
        log "Firewall disabled in config"
        return
    fi

    local input_policy forward_policy output_policy
    input_policy=$(echo "$config" | jq -r '.firewall.default_input_policy // "drop"' 2>/dev/null)
    forward_policy=$(echo "$config" | jq -r '.firewall.default_forward_policy // "drop"' 2>/dev/null)
    output_policy=$(echo "$config" | jq -r '.firewall.default_output_policy // "accept"' 2>/dev/null)

    cat > /etc/nftables/cbos.nft <<EOF
#!/usr/sbin/nft -f

flush ruleset

table inet cbos {
    # Input chain
    chain input {
        type filter hook input priority 0; policy $input_policy;

        # Allow loopback
        iifname "lo" accept

        # Allow established/related
        ct state established,related accept

        # ICMP
        ip protocol icmp accept
        ip6 nexthdr icmpv6 accept
EOF

    # Add allowed input rules
    echo "$config" | jq -c '.firewall.allowed_input[]?' 2>/dev/null | while IFS= read -r rule; do
        rule=$(echo "$rule" | sed 's/^"//; s/"$//')
        echo "        $rule" >> /etc/nftables/cbos.nft
    done

    # Add allowed networks
    echo "$config" | jq -c '.firewall.allowed_networks[]?' 2>/dev/null | while IFS= read -r net; do
        net=$(echo "$net" | sed 's/^"//; s/"$//')
        echo "        ip saddr $net accept" >> /etc/nftables/cbos.nft
    done

    cat >> /etc/nftables/cbos.nft <<EOF
    }

    # Forward chain
    chain forward {
        type filter hook forward priority 0; policy $forward_policy;
        ct state established,related accept
    }

    # Output chain
    chain output {
        type filter hook output priority 0; policy $output_policy;
    }
}
EOF
}

generate_aide() {
    local config="$1"
    local enabled
    enabled=$(echo "$config" | jq -r '.aide.enabled // true' 2>/dev/null)

    if [[ "$enabled" != "true" ]]; then
        log "AIDE disabled in config"
        return
    fi

    cat > /etc/aide.conf <<EOF
# CBOS AIDE Configuration (generated)
database=file:/var/lib/aide/aide.db
database_out=file:/var/lib/aide/aide.db.new
gzip_dbout=yes
verbose=5

FIPSR = p+i+n+u+g+s+m+c+sha512
NORMAL = p+i+n+u+g+s+m+c+sha512
DIR = p+i+n+u+g
LOG = p+i+n+u+g+s+m+c+sha512
LSPP = p+i+n+u+g+s+m+c+sha512
DATAONLY = p+i+n+u+g+s+m+c+sha512

EOF

    echo "$config" | jq -c '.aide.databases[]?' 2>/dev/null | while IFS= read -r db; do
        local path rule
        path=$(echo "$db" | jq -r '.path')
        rule=$(echo "$db" | jq -r '.rule')
        echo "$path $rule" >> /etc/aide.conf

        local excludes
        excludes=$(echo "$db" | jq -c '.exclude[]?' 2>/dev/null)
        if [[ -n "$excludes" ]]; then
            echo "$excludes" | while IFS= read -r excl; do
                excl=$(echo "$excl" | sed 's/^"//; s/"$//')
                echo "!$excl $rule" >> /etc/aide.conf
            done
        fi
    done
}

validate_config() {
    log "Validating security configuration..."

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log "ERROR: Config file $CONFIG_FILE not found"
        return 1
    fi

    local config
    config=$(parse_yaml "$CONFIG_FILE")

    if [[ "$config" == "{}" ]]; then
        log "ERROR: Failed to parse config file"
        return 1
    fi

    # Check required sections
    local sections=("fail2ban" "auditd" "ssh" "firewall" "aide" "rkhunter" "logwatch")
    for section in "${sections[@]}"; do
        local enabled
        enabled=$(echo "$config" | jq -r ".$section.enabled // true" 2>/dev/null)
        log "  $section: enabled=$enabled"
    done

    # Validate nftables syntax
    if command -v nft >/dev/null 2>&1; then
        nft -c /etc/nftables/cbos.nft 2>/dev/null && log "  nftables: syntax OK" || log "  nftables: WARNING - syntax check failed"
    fi

    # Validate SSH config
    sshd -t 2>/dev/null && log "  sshd: syntax OK" || log "  sshd: WARNING - syntax check failed"

    log "Validation complete"
    return 0
}

fail2ban_reload() {
    log "Reloading fail2ban..."
    fail2ban-client reload 2>/dev/null || systemctl reload fail2ban 2>/dev/null || true
}

audit_reload() {
    log "Reloading auditd rules..."
    augenrules --load 2>/dev/null || systemctl reload auditd 2>/dev/null || true
}

ssh_reload() {
    log "Reloading SSH..."
    systemctl reload sshd 2>/dev/null || rc-service sshd reload 2>/dev/null || true
}

# Main command dispatch
case "${1:-help}" in
    generate)
        generate_configs
        ;;
    firewall-add)
        # Not implemented in detail - would modify nftables directly
        log "firewall-add not fully implemented"
        ;;
    firewall-remove)
        log "firewall-remove not fully implemented"
        ;;
    fail2ban-reload)
        fail2ban_reload
        ;;
    audit-reload)
        audit_reload
        ;;
    ssh-reload)
        ssh_reload
        ;;
    validate)
        validate_config
        ;;
    help|--help|-h)
        usage
        ;;
    *)
        log "Unknown command: $1"
        usage
        exit 1
        ;;
esac