#!/bin/bash
# Containers Module Configuration

set -euo pipefail

CONFIG_FILE="/etc/cbos/modules/containers.yaml"

log() { echo "[CONTAINERS] $*"; }

main() {
    log "Configuring containers..."

    # Regenerate containers.conf from config
    if [ -f "$CONFIG_FILE" ]; then
        # Parse config and update /etc/containers/containers.conf
        log "Updating container configuration..."
    fi

    # Setup external storage if configured
    setup_external_storage
}

setup_external_storage() {
    # Check if external storage is configured
    if grep -q 'external_storage:' "$CONFIG_FILE" 2>/dev/null; then
        local ext_path=$(grep 'external_storage:' "$CONFIG_FILE" | awk '{print $2}')
        if [ -d "$ext_path" ]; then
            log "Setting up external storage at $ext_path"
            rm -rf /var/lib/containers/storage
            ln -sfn "$ext_path" /var/lib/containers/storage
        fi
    fi
}

case "${1:-}" in
    generate-systemd)
        CONTAINER_NAME="${2:-}"
        [ -z "$CONTAINER_NAME" ] && { echo "Usage: $0 generate-systemd <container_name>"; exit 1; }

        log "Generating systemd unit for $CONTAINER_NAME"
        podman generate systemd --name "$CONTAINER_NAME" --new --files --restart-policy=always
        log "Generated files in current directory. Install with: sudo cp container-$CONTAINER_NAME.service /etc/systemd/system/"
        ;;
    *)
        main
        ;;
esac