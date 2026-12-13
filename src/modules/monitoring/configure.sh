#!/bin/bash
# Monitoring Module Configuration

set -euo pipefail

CONFIG_FILE="/etc/cbos/modules/monitoring.yaml"

log() { echo "[MONITORING] $*"; }

main() {
    log "Configuring monitoring..."

    # Regenerate Prometheus config from CBOS config
    if [ -f "$CONFIG_FILE" ]; then
        log "Updating Prometheus scrape targets..."
        regenerate_prometheus_config
    fi

    # Update Grafana dashboards
    update_grafana_dashboards
}

regenerate_prometheus_config() {
    # Parse config for additional scrape targets
    # For now, ensure file_sd directory exists
    mkdir -p /etc/prometheus/file_sd

    # Generate service discovery for CBOS modules
    cat > /etc/prometheus/file_sd/cbos-modules.json <<EOF
[
  {
    "targets": ["localhost:9090"],
    "labels": {"job": "prometheus", "module": "core"}
  },
  {
    "targets": ["localhost:9100"],
    "labels": {"job": "node-exporter", "module": "core"}
  },
  {
    "targets": ["localhost:3000"],
    "labels": {"job": "grafana", "module": "monitoring"}
  },
  {
    "targets": ["localhost:3001"],
    "labels": {"job": "uptime-kuma", "module": "monitoring"}
  },
  {
    "targets": ["localhost:8080"],
    "labels": {"job": "cadvisor", "module": "containers"}
  }
]
EOF

    # Reload Prometheus
    systemctl reload prometheus 2>/dev/null || true
}

update_grafana_dashboards() {
    log "Updating Grafana dashboards..."
    # Dashboards are provisioned from /var/lib/grafana/dashboards
    # Just ensure directory exists
    mkdir -p /var/lib/grafana/dashboards
}

case "${1:-}" in
    add-target)
        TARGET_NAME="${2:-}"
        TARGET_ENDPOINT="${3:-}"
        TARGET_LABELS="${4:-}"

        [ -z "$TARGET_NAME" ] && { echo "Usage: $0 add-target <name> <endpoint> [labels_json]"; exit 1; }

        log "Adding scrape target: $TARGET_NAME at $TARGET_ENDPOINT"

        # Add to file_sd
        cat > "/etc/prometheus/file_sd/${TARGET_NAME}.json" <<EOF
[
  {
    "targets": ["${TARGET_ENDPOINT}"],
    "labels": {"job": "${TARGET_NAME}", ${TARGET_LABELS:-}}
  }
]
EOF

        systemctl reload prometheus 2>/dev/null || true
        ;;
    remove-target)
        TARGET_NAME="${2:-}"
        [ -z "$TARGET_NAME" ] && { echo "Usage: $0 remove-target <name>"; exit 1; }

        log "Removing scrape target: $TARGET_NAME"
        rm -f "/etc/prometheus/file_sd/${TARGET_NAME}.json"
        systemctl reload prometheus 2>/dev/null || true
        ;;
    uptime-add)
        NAME="${2:-}"
        URL="${3:-}"
        [ -z "$NAME" ] || [ -z "$URL" ] && { echo "Usage: $0 uptime-add <name> <url>"; exit 1; }

        log "Adding uptime check: $NAME -> $URL"
        # Would use uptime-kuma API
        ;;
    *)
        main
        ;;
esac