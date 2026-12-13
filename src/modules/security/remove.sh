#!/bin/bash
# Security Module Removal

set -euo pipefail

log() { echo "[SECURITY] $*"; }

main() {
    log "Removing Security module..."

    # Stop and disable services
    systemctl stop fail2ban auditd aide-check.timer rkhunter-scan.timer logwatch.timer 2>/dev/null || true
    systemctl disable fail2ban auditd aide-check.timer rkhunter-scan.timer logwatch.timer 2>/dev/null || true

    # Remove packages
    apk del --no-cache \
        fail2ban \
        audit \
        lynis \
        rkhunter \
        aide \
        sshguard \
        logwatch 2>/dev/null || true

    # Remove configs
    rm -rf /etc/fail2ban/jail.d/cbos.conf
    rm -rf /etc/fail2ban/filter.d/cbos-dashboard.conf
    rm -rf /etc/audit/rules.d/cbos.rules
    rm -rf /etc/ssh/sshd_config.d/99-cbos-hardening.conf
    rm -rf /etc/nftables/cbos.nft
    rm -rf /etc/aide.conf
    rm -rf /var/lib/aide/aide.db
    rm -rf /var/lib/aide/aide.db.new
    rm -rf /etc/systemd/system/aide-check.service
    rm -rf /etc/systemd/system/aide-check.timer
    rm -rf /etc/systemd/system/rkhunter-scan.service
    rm -rf /etc/systemd/system/rkhunter-scan.timer
    rm -rf /etc/systemd/system/logwatch.service
    rm -rf /etc/systemd/system/logwatch.timer
    rm -rf /etc/logwatch/conf/logwatch.conf

    # Remove state
    rm -rf /var/lib/cbos/modules/security

    log "Security module removed successfully"
}

main "$@"