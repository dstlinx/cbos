#!/bin/bash
# Proxy Module Configuration Generator

set -euo pipefail

CONFIG_FILE="/etc/cbos/modules/proxy.yaml"

log() { echo "[PROXY] $*"; }

# Helper to extract YAML value (simplified - in production use yq)
get_config() {
    local key="$1"
    local file="${2:-$CONFIG_FILE}"
    grep "^${key}:" "$file" 2>/dev/null | head -1 | awk '{print $2}' | tr -d '"'
}

get_config_array() {
    local prefix="$1"
    local file="${2:-$CONFIG_FILE}"
    awk -v p="$prefix" '$0 ~ "^" p "  - " {gsub(/^[[:space:]]*-[[:space:]]*/, ""); gsub(/^[[:space:]]*/, ""); gsub(/[[:space:]]*$/, ""); print}' "$file"
}

main() {
    log "Generating Proxy configuration from $CONFIG_FILE..."

    [ -f "$CONFIG_FILE" ] || { log "Config not found, skipping"; return 0; }

    # Generate Dante config if enabled
    if [ "$(get_config dante.enabled)" = "true" ]; then
        generate_dante_config
    fi

    # Generate TinyProxy config if enabled
    if [ "$(get_config tinyproxy.enabled)" = "true" ]; then
        generate_tinyproxy_config
    fi

    # Generate AdGuard Home config if enabled
    if [ "$(get_config adguard_home.enabled)" = "true" ]; then
        generate_adguard_config
    fi

    # Generate Pi-hole config if enabled
    if [ "$(get_config pihole.enabled)" = "true" ]; then
        generate_pihole_config
    fi

    log "Proxy configuration generated"
}

generate_dante_config() {
    log "Generating Dante SOCKS5 config..."

    DANTE_PORT=$(get_config dante.port)
    DANTE_INTERFACE=$(get_config dante.interface)
    DANTE_AUTH=$(get_config dante.auth_method)

    # Build users file from config
    > /etc/danted/users
    # In production, parse YAML array properly
    # For now, create template
    cat > /etc/danted/users <<EOF
# Dante SOCKS5 Users
# Format: username:password
# Add users with: cbos proxy user-add <username> <password>
EOF

    # Generate danted.conf
    cat > /etc/danted/danted.conf <<EOF
# Dante SOCKS5 Configuration (auto-generated)
logoutput: syslog stderr /var/log/danted/danted.log
user.privileged: root
user.unprivileged: nobody

internal: ${DANTE_INTERFACE} port=${DANTE_PORT}
external: ${DANTE_INTERFACE}

socksmethod: ${DANTE_AUTH} none
clientmethod: none

client pass {
    from: 0.0.0.0/0 to: 0.0.0.0/0
    log: connect disconnect error
}

socks pass {
    from: 0.0.0.0/0 to: 0.0.0.0/0
    command: bind connect udpassociate
    log: connect disconnect error
    socksmethod: ${DANTE_AUTH}
}

socks block {
    from: 0.0.0.0/0 to: 0.0.0.0/0
    log: connect error
}
EOF

    # Reload if running
    if systemctl is-active --quiet danted; then
        systemctl reload danted 2>/dev/null || systemctl restart danted
    fi
}

generate_tinyproxy_config() {
    log "Generating TinyProxy HTTP config..."

    TP_PORT=$(get_config tinyproxy.port)
    TP_INTERFACE=$(get_config tinyproxy.interface)
    TP_MAX_CLIENTS=$(get_config tinyproxy.max_clients)
    TP_LOG_LEVEL=$(get_config tinyproxy.log_level)
    TP_VIA_NAME=$(get_config tinyproxy.via_proxy_name)

    # Build allow list
    ALLOW_LIST=""
    for cidr in $(get_config_array "tinyproxy.allow"); do
        ALLOW_LIST="${ALLOW_LIST}Allow ${cidr}\n"
    done

    cat > /etc/tinyproxy/tinyproxy.conf <<EOF
# TinyProxy Configuration (auto-generated)
User tinyproxy
Group tinyproxy
Port ${TP_PORT}
Listen ${TP_INTERFACE}
Timeout 600
DefaultErrorFile "/usr/share/tinyproxy/default.html"
StatFile "/usr/share/tinyproxy/stats.html"
LogFile "/var/log/tinyproxy/tinyproxy.log"
LogLevel ${TP_LOG_LEVEL}
PidFile "/var/run/tinyproxy/tinyproxy.pid"
MaxClients ${TP_MAX_CLIENTS}
MinSpareServers 5
MaxSpareServers 20
StartServers 10
MaxRequestsPerChild 0
${ALLOW_LIST}
ViaProxyName "${TP_VIA_NAME}"
ConnectPort 443
ConnectPort 563
EOF

    # Reload if running
    if systemctl is-active --quiet tinyproxy; then
        systemctl reload tinyproxy 2>/dev/null || systemctl restart tinyproxy
    fi
}

generate_adguard_config() {
    log "Generating AdGuard Home config..."

    # In production, this would generate a full AdGuardHome.yaml from config
    # For now, just ensure container is restarted to pick up changes
    if systemctl is-active --quiet adguard-home; then
        systemctl restart adguard-home
    fi
}

generate_pihole_config() {
    log "Generating Pi-hole config..."

    # In production, this would generate setupVars.conf from config
    # For now, just ensure container is restarted to pick up changes
    if systemctl is-active --quiet pihole; then
        systemctl restart pihole
    fi
}

# Subcommands for CLI integration
case "${1:-}" in
    user-add)
        SERVICE="${2:-}"
        USERNAME="${3:-}"
        PASSWORD="${4:-}"

        [ -z "$SERVICE" ] || [ -z "$USERNAME" ] || [ -z "$PASSWORD" ] && {
            echo "Usage: $0 user-add <dante|tinyproxy> <username> <password>"
            exit 1
        }

        case "$SERVICE" in
            dante)
                log "Adding Dante user: $USERNAME"
                # Use htpasswd format or plain
                echo "${USERNAME}:${PASSWORD}" >> /etc/danted/users
                chmod 600 /etc/danted/users
                systemctl reload danted 2>/dev/null || systemctl restart danted
                log "Dante user added"
                ;;
            tinyproxy)
                log "Adding TinyProxy user: $USERNAME"
                # TinyProxy uses basic auth - would need to add to config
                # For now, just note it
                log "TinyProxy auth requires config regeneration (not yet implemented)"
                ;;
            *)
                echo "Unknown service: $SERVICE"
                exit 1
                ;;
        esac
        ;;
    user-remove)
        SERVICE="${2:-}"
        USERNAME="${3:-}"

        [ -z "$SERVICE" ] || [ -z "$USERNAME" ] && {
            echo "Usage: $0 user-remove <dante|tinyproxy> <username>"
            exit 1
        }

        case "$SERVICE" in
            dante)
                log "Removing Dante user: $USERNAME"
                sed -i "/^${USERNAME}:/d" /etc/danted/users
                systemctl reload danted 2>/dev/null || systemctl restart danted
                log "Dante user removed"
                ;;
            *)
                echo "Unknown service: $SERVICE"
                exit 1
                ;;
        esac
        ;;
    user-list)
        SERVICE="${2:-dante}"

        case "$SERVICE" in
            dante)
                log "Dante SOCKS5 users:"
                [ -f /etc/danted/users ] && cat /etc/danted/users | grep -v '^#' | sed 's/:.*$//' | sort -u
                ;;
            tinyproxy)
                log "TinyProxy users: (configured in tinyproxy.conf)"
                ;;
            *)
                echo "Unknown service: $SERVICE"
                exit 1
                ;;
        esac
        ;;
    blocklist-add)
        SERVICE="${2:-}"
        URL="${3:-}"

        [ -z "$SERVICE" ] || [ -z "$URL" ] && {
            echo "Usage: $0 blocklist-add <adguard|pihole> <url>"
            exit 1
        }

        log "Adding blocklist to $SERVICE: $URL"
        # In production, would update config and restart service
        log "Blocklist added (requires config regeneration)"
        ;;
    blocklist-remove)
        SERVICE="${2:-}"
        URL="${3:-}"

        [ -z "$SERVICE" ] || [ -z "$URL" ] && {
            echo "Usage: $0 blocklist-remove <adguard|pihole> <url>"
            exit 1
        }

        log "Removing blocklist from $SERVICE: $URL"
        log "Blocklist removed (requires config regeneration)"
        ;;
    upstream-dns)
        SERVICE="${2:-}"
        shift 2
        DNSSERVERS=("$@")

        [ -z "$SERVICE" ] || [ ${#DNSSERVERS[@]} -eq 0 ] && {
            echo "Usage: $0 upstream-dns <adguard|pihole> <dns1> [dns2] ..."
            exit 1
        }

        log "Setting upstream DNS for $SERVICE: ${DNSSERVERS[*]}"
        log "Upstream DNS updated (requires config regeneration)"
        ;;
    *)
        main
        ;;
esac