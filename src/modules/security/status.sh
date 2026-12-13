#!/bin/bash
# Security Module Status - Outputs JSON

set -euo pipefail

get_service_status() {
    local service="$1"
    local active="inactive"
    local enabled="disabled"

    if systemctl is-active "$service" >/dev/null 2>&1; then
        active="active"
    elif rc-service "$service" status >/dev/null 2>&1; then
        active="active"
    fi

    if systemctl is-enabled "$service" >/dev/null 2>&1; then
        enabled="enabled"
    elif rc-update show | grep -q "^$service"; then
        enabled="enabled"
    fi

    echo "{\"name\":\"$service\",\"active\":\"$active\",\"enabled\":\"$enabled\"}"
}

get_fail2ban_status() {
    local status
    if command -v fail2ban-client >/dev/null 2>&1; then
        status=$(fail2ban-client status 2>/dev/null || echo "inactive")
        local jails
        jails=$(fail2ban-client status 2>/dev/null | grep "Jail list:" | sed 's/.*Jail list:[[:space:]]*//' | tr ',' '\n' | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//' | grep -v '^$' | wc -l)
        echo "{\"status\":\"active\",\"jail_count\":$jails}"
    else
        echo "{\"status\":\"not_installed\",\"jail_count\":0}"
    fi
}

get_auditd_status() {
    local status="inactive"
    local rules_count=0

    if systemctl is-active auditd >/dev/null 2>&1 || rc-service auditd status >/dev/null 2>&1; then
        status="active"
        rules_count=$(auditctl -l 2>/dev/null | wc -l)
    fi

    echo "{\"status\":\"$status\",\"rules_loaded\":$rules_count}"
}

get_ssh_status() {
    local config_check="unknown"
    if sshd -t 2>/dev/null; then
        config_check="valid"
    else
        config_check="invalid"
    fi

    local port
    port=$(grep -h "^Port " /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | head -1 | awk '{print $2}')
    port=${port:-22}

    local password_auth
    password_auth=$(grep -h "^PasswordAuthentication " /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | head -1 | awk '{print $2}')
    password_auth=${password_auth:-yes}

    local root_login
    root_login=$(grep -h "^PermitRootLogin " /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | head -1 | awk '{print $2}')
    root_login=${root_login:-prohibit-password}

    echo "{\"config_check\":\"$config_check\",\"port\":$port,\"password_authentication\":\"$password_auth\",\"permit_root_login\":\"$root_login\"}"
}

get_firewall_status() {
    local rules_count=0
    local tables=()

    if command -v nft >/dev/null 2>&1; then
        tables=$(nft list tables 2>/dev/null | grep "table inet" | awk '{print $3}' | tr '\n' ',' | sed 's/,$//')
        rules_count=$(nft list ruleset 2>/dev/null | grep -c "^[[:space:]]*[a-z]" || echo 0)
    fi

    echo "{\"backend\":\"nftables\",\"tables\":\"$tables\",\"rule_count\":$rules_count}"
}

get_aide_status() {
    local db_exists="false"
    local db_size=0
    local last_check="never"

    if [[ -f /var/lib/aide/aide.db ]]; then
        db_exists="true"
        db_size=$(stat -c%s /var/lib/aide/aide.db 2>/dev/null || echo 0)
    fi

    if [[ -f /var/log/aide/aide.log ]]; then
        last_check=$(stat -c%y /var/log/aide/aide.log 2>/dev/null | cut -d' ' -f1)
    fi

    local timer_active="inactive"
    if systemctl is-active aide-check.timer >/dev/null 2>&1; then
        timer_active="active"
    fi

    echo "{\"database_exists\":$db_exists,\"database_size\":$db_size,\"last_check\":\"$last_check\",\"timer\":\"$timer_active\"}"
}

get_rkhunter_status() {
    local last_scan="never"
    local warnings=0

    if [[ -f /var/log/rkhunter.log ]]; then
        last_scan=$(stat -c%y /var/log/rkhunter.log 2>/dev/null | cut -d' ' -f1)
        warnings=$(grep -c "Warning:" /var/log/rkhunter.log 2>/dev/null || echo 0)
    fi

    local timer_active="inactive"
    if systemctl is-active rkhunter-scan.timer >/dev/null 2>&1; then
        timer_active="active"
    fi

    echo "{\"last_scan\":\"$last_scan\",\"warnings\":$warnings,\"timer\":\"$timer_active\"}"
}

get_logwatch_status() {
    local last_report="never"
    local timer_active="inactive"

    if [[ -f /var/cache/logwatch/logwatch.log ]]; then
        last_report=$(stat -c%y /var/cache/logwatch/logwatch.log 2>/dev/null | cut -d' ' -f1)
    fi

    if systemctl is-active logwatch.timer >/dev/null 2>&1; then
        timer_active="active"
    fi

    echo "{\"last_report\":\"$last_report\",\"timer\":\"$timer_active\"}"
}

get_lynis_status() {
    local installed="false"
    local last_audit="never"

    if command -v lynis >/dev/null 2>&1; then
        installed="true"
        if [[ -f /var/log/lynis.log ]]; then
            last_audit=$(stat -c%y /var/log/lynis.log 2>/dev/null | cut -d' ' -f1)
        fi
    fi

    echo "{\"installed\":$installed,\"last_audit\":\"$last_audit\"}"
}

get_installed_status() {
    if [[ -f /var/lib/cbos/modules/security/installed ]]; then
        echo "true"
    else
        echo "false"
    fi
}

main() {
    local installed
    installed=$(get_installed_status)

    local fail2ban_status audit_status ssh_status firewall_status
    local aide_status rkhunter_status logwatch_status lynis_status

    fail2ban_status=$(get_fail2ban_status)
    audit_status=$(get_auditd_status)
    ssh_status=$(get_ssh_status)
    firewall_status=$(get_firewall_status)
    aide_status=$(get_aide_status)
    rkhunter_status=$(get_rkhunter_status)
    logwatch_status=$(get_logwatch_status)
    lynis_status=$(get_lynis_status)

    local services_json
    services_json="[$(get_service_status fail2ban),$(get_service_status auditd),$(get_service_status aide-check.timer),$(get_service_status rkhunter-scan.timer),$(get_service_status logwatch.timer)]"

    cat <<EOF
{
  "module": "security",
  "installed": $installed,
  "version": "1.0.0",
  "services": $services_json,
  "fail2ban": $fail2ban_status,
  "auditd": $audit_status,
  "ssh": $ssh_status,
  "firewall": $firewall_status,
  "aide": $aide_status,
  "rkhunter": $rkhunter_status,
  "logwatch": $logwatch_status,
  "lynis": $lynis_status,
  "timestamp": "$(date -Iseconds)"
}
EOF
}

main "$@"