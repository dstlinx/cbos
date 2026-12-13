#!/bin/bash
# Containers Module Status

set -euo pipefail

output_json() {
    local podman_active=false
    local container_count=0
    local running_count=0
    local image_count=0
    local storage_usage=0

    if command -v podman >/dev/null 2>&1; then
        # Check if podman socket is active
        systemctl is-active --quiet podman.socket && podman_active=true

        # Count containers
        container_count=$(podman ps -a --format "{{.ID}}" 2>/dev/null | wc -l)
        running_count=$(podman ps --format "{{.ID}}" 2>/dev/null | wc -l)
        image_count=$(podman images --format "{{.ID}}" 2>/dev/null | wc -l)

        # Storage usage
        storage_usage=$(du -sb /var/lib/containers/storage 2>/dev/null | cut -f1 || echo 0)
    fi

    cat <<EOF
{
    "podman_socket": $podman_active,
    "containers": {
        "total": $container_count,
        "running": $running_count,
        "stopped": $((container_count - running_count))
    },
    "images": $image_count,
    "storage_bytes": $storage_usage,
    "storage_human": "$(numfmt --to=iec $storage_usage 2>/dev/null || echo "${storage_usage}B")"
}
EOF
}

case "${1:-json}" in
    json) output_json ;;
    containers)
        podman ps -a --format "table {{.ID}}\t{{.Names}}\t{{.Status}}\t{{.Image}}" 2>/dev/null || echo "No containers"
        ;;
    images)
        podman images --format "table {{.Repository}}\t{{.Tag}}\t{{.Size}}" 2>/dev/null || echo "No images"
        ;;
    *) output_json ;;
esac