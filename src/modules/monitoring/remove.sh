#!/bin/bash
# Monitoring Module Remover

set -euo pipefail

log() { echo "[MONITORING] $*"; }

main() {
    log "Removing Monitoring module..."

    # Stop and disable services
    for svc in prometheus node-exporter grafana uptime-kuma cadvisor; do
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
    done

    # Stop and remove containers
    podman stop grafana uptime-kuma cadvisor 2>/dev/null || true
    podman rm -f grafana uptime-kuma cadvisor 2>/dev/null || true

    # Remove firewall rules
    nft delete table inet cbos_monitoring 2>/dev/null || true

    # Remove packages
    apk del --no-cache \
        prometheus \
        node-exporter 2>/dev/null || true

    # Remove systemd services
    rm -f /etc/systemd/system/prometheus.service
    rm -f /etc/systemd/system/node-exporter.service
    rm -f /etc/systemd/system/grafana.service
    rm -f /etc/systemd/system/uptime-kuma.service
    rm -f /etc/systemd/system/cadvisor.service

    # Remove users
    deluser prometheus 2>/dev/null || true
    deluser node-exporter 2>/dev/null || true

    # Remove installed marker
    rm -f /var/lib/cbos/modules/monitoring/installed

    log "Monitoring module removed"
}

main "$@"