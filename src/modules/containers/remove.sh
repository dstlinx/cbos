#!/bin/bash
# Containers Module Remover

set -euo pipefail

log() { echo "[CONTAINERS] $*"; }

main() {
    log "Removing Containers module..."

    # Stop all containers
    podman stop -a 2>/dev/null || true

    # Disable services
    systemctl disable --now podman.socket podman-auto-update.timer 2>/dev/null || true

    # Remove packages
    apk del --no-cache \
        podman \
        podman-compose \
        docker-cli \
        docker-compose \
        containernetworking-plugins \
        slirp4netns \
        fuse-overlayfs \
        catatonit \
        crun \
        runc \
        skopeo \
        buildah 2>/dev/null || true

    # Remove configs
    rm -f /usr/local/bin/docker /usr/local/bin/docker-compose
    rm -f /etc/sysctl.d/99-containers.conf /etc/sysctl.d/99-container-forwarding.conf
    rm -rf /etc/containers /etc/cni/net.d/87-podman-bridge.conflist
    rm -rf /var/lib/containers /var/lib/docker
    rm -f /etc/systemd/system/generators/podman-generator

    # Remove subuid/subgid entries
    sed -i '/^cbos:/d' /etc/subuid /etc/subgid 2>/dev/null || true

    # Remove installed marker
    rm -f /var/lib/cbos/modules/containers/installed

    log "Containers module removed"
}

main "$@"