#!/bin/bash
# Monitoring Module Status Check

set -euo pipefail

output_json() {
    local prometheus_active=false
    local node_exporter_active=false
    local grafana_active=false
    local uptime_kuma_active=false
    local cadvisor_active=false
    local targets_up=0
    local targets_total=0

    # Check services
    systemctl is-active --quiet prometheus && prometheus_active=true
    systemctl is-active --quiet node-exporter && node_exporter_active=true
    systemctl is-active --quiet grafana && grafana_active=true
    systemctl is-active --quiet uptime-kuma && uptime_kuma_active=true
    systemctl is-active --quiet cadvisor && cadvisor_active=true

    # Get Prometheus targets
    if [ "$prometheus_active" = true ] && command -v curl >/dev/null 2>&1; then
        local targets_json
        targets_json=$(curl -sf http://localhost:9090/api/v1/targets 2>/dev/null || echo '{"data":{"activeTargets":[]}}')
        targets_up=$(echo "$targets_json" | jq '[.data.activeTargets[] | select(.health=="up")] | length')
        targets_total=$(echo "$targets_json" | jq '.data.activeTargets | length')
    fi

    cat <<EOF
{
    "prometheus": {
        "active": $prometheus_active,
        "targets_up": $targets_up,
        "targets_total": $targets_total
    },
    "node_exporter": {
        "active": $node_exporter_active
    },
    "grafana": {
        "active": $grafana_active
    },
    "uptime_kuma": {
        "active": $uptime_kuma_active
    },
    "cadvisor": {
        "active": $cadvisor_active
    }
}
EOF
}

case "${1:-json}" in
    json) output_json ;;
    prometheus) systemctl is-active --quiet prometheus && echo "active" || echo "inactive" ;;
    node-exporter) systemctl is-active --quiet node-exporter && echo "active" || echo "inactive" ;;
    grafana) systemctl is-active --quiet grafana && echo "active" || echo "inactive" ;;
    uptime-kuma) systemctl is-active --quiet uptime-kuma && echo "active" || echo "inactive" ;;
    cadvisor) systemctl is-active --quiet cadvisor && echo "active" || echo "inactive" ;;
    *) output_json ;;
esac