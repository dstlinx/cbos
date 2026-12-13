#!/bin/bash
# Security Module Installer

set -euo pipefail

log() { echo "[SECURITY] $*"; }

main() {
    log "Installing Security module..."

    # Install packages
    apk add --no-cache \
        fail2ban \
        audit \
        lynis \
        rkhunter \
        aide \
        sshguard \
        iptables \
        ip6tables \
        nftables \
        logwatch

    # Configure fail2ban
    setup_fail2ban

    # Configure auditd
    setup_auditd

    # Configure SSH hardening
    setup_ssh_hardening

    # Configure firewall defaults
    setup_firewall

    # Setup integrity checking (AIDE)
    setup_aide

    # Setup rkhunter
    setup_rkhunter

    # Setup logwatch
    setup_logwatch

    # Enable services
    systemctl enable fail2ban auditd 2>/dev/null || true

    # Mark installed
    mkdir -p /var/lib/cbos/modules/security
    touch /var/lib/cbos/modules/security/installed

    log "Security module installed successfully"
}

setup_fail2ban() {
    log "Configuring fail2ban..."

    mkdir -p /etc/fail2ban/jail.d

    cat > /etc/fail2ban/jail.d/cbos.conf <<EOF
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
backend = systemd
banaction = nftables-multiport
ignoreip = 127.0.0.1/8 ::1

[sshd]
enabled = true
port = ssh
filter = sshd
logpath = %(sshd_log)s
maxretry = 3

[sshd-ddos]
enabled = true
port = ssh
filter = sshd-ddos
logpath = %(sshd_log)s
maxretry = 3

[nginx-http-auth]
enabled = true
port = http,https
filter = nginx-http-auth
logpath = /var/log/nginx/error.log

[nginx-limit-req]
enabled = true
port = http,https
filter = nginx-limit-req
logpath = /var/log/nginx/error.log
maxretry = 10

[cbos-dashboard]
enabled = true
port = 8443
filter = cbos-dashboard
logpath = /var/log/cbos/dashboard.log
maxretry = 5

[recidive]
enabled = true
logpath = /var/log/fail2ban.log
bantime = 1w
findtime = 1d
maxretry = 3
EOF

    # Custom filter for cbos dashboard
    cat > /etc/fail2ban/filter.d/cbos-dashboard.conf <<EOF
[Definition]
failregex = ^.*Failed login for <HOST>.*$
            ^.*Invalid token from <HOST>.*$
ignoreregex =
EOF
}

setup_auditd() {
    log "Configuring auditd..."

    cat > /etc/audit/rules.d/cbos.rules <<EOF
# CBOS Audit Rules
# Delete all existing rules
-D

# Buffer size
-b 8192

# Failure mode
-f 1

# Monitor authentication
-w /etc/passwd -p wa -k identity
-w /etc/group -p wa -k identity
-w /etc/shadow -p wa -k identity
-w /etc/sudoers -p wa -k identity
-w /etc/ssh/sshd_config -p wa -k ssh

# Monitor CBOS config
-w /etc/cbos -p wa -k cbos-config

# Monitor network config
-w /etc/network -p wa -k network
-w /etc/hosts -p wa -k network
-w /etc/resolv.conf -p wa -k network

# Monitor modules
-w /usr/lib/cbos/modules -p wa -k modules

# Monitor kernel modules
-w /sbin/insmod -p x -k modules
-w /sbin/rmmod -p x -k modules
-w /sbin/modprobe -p x -k modules

# Monitor login/logout
-w /var/log/lastlog -p wa -k logins
-w /var/log/faillog -p wa -k logins

# Monitor cron
-w /etc/cron.allow -p wa -k cron
-w /etc/cron.deny -p wa -k cron
-w /etc/crontab -p wa -k cron
-w /etc/cron.d -p wa -k cron

# Make config immutable (requires reboot to change)
-e 2
EOF
}

setup_ssh_hardening() {
    log "Hardening SSH..."

    cat > /etc/ssh/sshd_config.d/99-cbos-hardening.conf <<EOF
# CBOS SSH Hardening
Protocol 2

# Authentication
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
PermitEmptyPasswords no
ChallengeResponseAuthentication no
UsePAM yes
AuthenticationMethods publickey

# Network
Port 22
AddressFamily any
ListenAddress 0.0.0.0
ListenAddress ::

# Crypto
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr
MACs hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com,umac-128-etm@openssh.com
KexAlgorithms curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group-exchange-sha256
HostKeyAlgorithms ssh-ed25519-cert-v01@openssh.com,rsa-sha2-512-cert-v01@openssh.com,ssh-ed25519,rsa-sha2-512

# Session
ClientAliveInterval 300
ClientAliveCountMax 2
MaxAuthTries 3
MaxSessions 4
LoginGraceTime 30
Banner /etc/issue.net

# Forwarding
AllowAgentForwarding no
AllowTcpForwarding no
GatewayPorts no
PermitTunnel no
X11Forwarding no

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

setup_firewall() {
    log "Setting up default firewall..."

    # nftables base config
    cat > /etc/nftables/cbos.nft <<EOF
#!/usr/sbin/nft -f

flush ruleset

table inet cbos {
    # Input chain
    chain input {
        type filter hook input priority 0; policy drop;

        # Allow loopback
        iifname "lo" accept

        # Allow established/related
        ct state established,related accept

        # ICMP
        ip protocol icmp accept
        ip6 nexthdr icmpv6 accept

        # SSH
        tcp dport 22 ct state new limit rate 3/minute accept

        # Dashboard (HTTPS)
        tcp dport 8443 ct state new accept

        # DHCP client
        udp dport 68 accept

        # mDNS
        udp dport 5353 accept

        # Allow from LAN (adjust as needed)
        # ip saddr 192.168.0.0/16 accept
        # ip saddr 10.0.0.0/8 accept
    }

    # Forward chain
    chain forward {
        type filter hook forward priority 0; policy drop;
        ct state established,related accept
    }

    # Output chain
    chain output {
        type filter hook output priority 0; policy accept;
    }
}

# Module-specific tables will be added by modules
EOF

    # Enable nftables
    systemctl enable nftables 2>/dev/null || true
}

setup_aide() {
    log "Setting up AIDE integrity checker..."

    cat > /etc/aide.conf <<EOF
# CBOS AIDE Configuration
database=file:/var/lib/aide/aide.db
database_out=file:/var/lib/aide/aide.db.new
gzip_dbout=yes

# Verbose
verbose=5

# Rules
FIPSR = p+i+n+u+g+s+m+c+sha512
NORMAL = p+i+n+u+g+s+m+c+sha512
DIR = p+i+n+u+g
LOG = p+i+n+u+g+s+m+c+sha512
LSPP = p+i+n+u+g+s+m+c+sha512
DATAONLY = p+i+n+u+g+s+m+c+sha512

# System binaries
/bin FIPSR
/sbin FIPSR
/usr/bin FIPSR
/usr/sbin FIPSR
/usr/local/bin FIPSR
/usr/local/sbin FIPSR

# Libraries
/lib FIPSR
/lib64 FIPSR
/usr/lib FIPSR
/usr/lib64 FIPSR

# Config
/etc NORMAL
!/etc/mtab
!/etc/.*~
!/etc/ssh/ssh_host_.*_key
!/etc/ssh/ssh_host_.*_key.pub

# CBOS config
/etc/cbos LSPP

# Modules
/usr/lib/cbos/modules LSPP

# Logs
/var/log LOG

# Data
/var/lib/cbos DATAONLY

# Exclude
!/var/lib/cbos/ai-models
!/var/lib/cbos/docker
!/var/lib/cbos/backups
!/var/lib/aide
EOF

    # Initialize database
    aide --init 2>/dev/null || true
    mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db 2>/dev/null || true

    # Daily check timer
    cat > /etc/systemd/system/aide-check.service <<EOF
[Unit]
Description=AIDE Integrity Check
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/bin/aide --check
EOF

    cat > /etc/systemd/system/aide-check.timer <<EOF
[Unit]
Description=Daily AIDE Check

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl enable aide-check.timer 2>/dev/null || true
}

setup_rkhunter() {
    log "Setting up rkhunter..."

    # Update rkhunter data
    rkhunter --update 2>/dev/null || true
    rkhunter --propupd 2>/dev/null || true

    # Weekly scan timer
    cat > /etc/systemd/system/rkhunter-scan.service <<EOF
[Unit]
Description=rkhunter Rootkit Scan
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/bin/rkhunter --check --sk --nocolors --report-warnings-only
EOF

    cat > /etc/systemd/system/rkhunter-scan.timer <<EOF
[Unit]
Description=Weekly rkhunter Scan

[Timer]
OnCalendar=weekly
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl enable rkhunter-scan.timer 2>/dev/null || true
}

setup_logwatch() {
    log "Setting up logwatch..."

    cat > /etc/logwatch/conf/logwatch.conf <<EOF
# CBOS Logwatch Configuration
LogDir = /var/log
TmpDir = /var/cache/logwatch
Output = stdout
Format = text
Encode = none
MailTo = root
MailFrom = logwatch@cbos
Range = yesterday
Detail = Med
Service = All
Service = "-zz-disk_space"
Service = "-zz-network"
Service = "-zz-mail"
EOF

    # Daily timer
    cat > /etc/systemd/system/logwatch.service <<EOF
[Unit]
Description=Logwatch Daily Report
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/sbin/logwatch --output stdout --format text --range yesterday --detail Med
EOF

    cat > /etc/systemd/system/logwatch.timer <<EOF
[Unit]
Description=Daily Logwatch Report

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl enable logwatch.timer 2>/dev/null || true
}

main "$@"