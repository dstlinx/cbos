#!/bin/bash
# Proxy Module Status Check

set -euo pipefail

output_json() {
    local dante_active=false
    local tinyproxy_active=false
    local adguard_active=false
    local pihole_active=false
    local dante_users=0
    local tinyproxy_connections=0
    local adguard_stats=""
    local pihole_stats=""

    # Dante SOCKS5
    if systemctl is-active --quiet danted 2>/dev/null; then
        dante_active=true
        dante_users=$(grep -v '^#' /etc/danted/users 2>/dev/null | grep -c ':' || echo 0)
    fi

    # TinyProxy
    if systemctl is-active --quiet tinyproxy 2>/dev/null; then
        tinyproxy_active=true
        # Get connection count from stats
        tinyproxy_connections=$(curl -s http://localhost:8888/tinyproxy/stats 2>/dev/null | grep -oP 'Total connections:\s*\K\d+' || echo 0)
    fi

    # AdGuard Home
    if systemctl is-active --quiet adguard-home 2>/dev/null; then
        adguard_active=true
        # Try to get stats from API
        adguard_stats=$(curl -s http://localhost:3000/control/stats 2>/dev/null | jq -c '.' 2>/dev/null || echo '{}')
    fi

    # Pi-hole
    if systemctl is-active --quiet pihole 2>/dev/null; then
        pihole_active=true
        # Try to get stats from API
        pihole_stats=$(curl -s "http://localhost:8080/admin/api.php?summary" 2>/dev/null | jq -c '.' 2>/dev/null || echo '{}')
    fi

    cat <<EOF
{
    "dante": {
        "active": $dante_active,
        "users": $dante_users,
        "port": 1080,
        "protocol": "SOCKS5"
    },
    "tinyproxy": {
        "active": $tinyproxy_active,
        "connections": $tinyproxy_connections,
        "port": 8888,
        "protocol": "HTTP/HTTPS"
    },
    "adguard_home": {
        "active": $adguard_active,
        "port": 3000,
        "dns_port": 53,
        "stats": $adguard_stats
    },
    "pihole": {
        "active": $pihole_active,
        "web_port": 8080,
        "dns_port": 53,
        "stats": $pihole_stats
    }
}
EOF
}

case "${1:-json}" in
    json) output_json ;;
    dante)
        systemctl is-active --quiet danted && echo "active" || echo "inactive"
        ;;
    tinyproxy)
        systemctl is-active --quiet tinyproxy && echo "active" || echo "inactive"
        ;;
    adguard|adguard-home)
        systemctl is-active --quiet adguard-home && echo "active" || echo "inactive"
        ;;
    pihole)
        systemctl is-active --quiet pihole && echo "active" || echo "inactive"
        ;;
    users)
        [ -f /etc/danted/users ] && cat /etc/danted/users | grep -v '^#' | sed 's/:.*$//' | sort -u
        ;;
    stats)
        SERVICE="${2:-}"
        case "$SERVICE" in
            adguard)
                curl -s http://localhost:3000/control/stats 2>/dev/null | jq '.'
                ;;
            pihole)
                curl -s "http://localhost:8080/admin/api.php?summary" 2>/dev/null | jq '.'
                ;;
            tinyproxy)
                curl -s http://localhost:8888/tinyproxy/stats 2>/dev/null
                ;;
            *)
                echo "Usage: $0 stats <adguard|pihole|tinyproxy>"
                exit 1
                ;;
        esac
        ;;
    *) output_json ;;
esac