#!/bin/bash
# Containers Module Installer

set -euo pipefail

MODULE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="/etc/cbos/modules/containers.yaml"

log() { echo "[CONTAINERS] $*"; }

main() {
    log "Installing Containers module..."

    # Install packages
    apk add --no-cache \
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
        buildah

    # Configure rootless containers
    setup_rootless

    # Configure storage
    setup_storage

    # Configure networking
    setup_networking

    # Systemd integration
    setup_systemd

    # Auto-update timer
    setup_auto_update

    # Docker CLI compatibility
    setup_docker_compat

    # Mark installed
    mkdir -p /var/lib/cbos/modules/containers
    touch /var/lib/cbos/modules/containers/installed

    log "Containers module installed successfully"
}

setup_rootless() {
    log "Configuring rootless containers..."

    # Enable user namespaces
    echo "user.max_user_namespaces=28633" > /etc/sysctl.d/99-containers.conf
    echo "user.max_net_namespaces=28633" >> /etc/sysctl.d/99-containers.conf
    sysctl -p /etc/sysctl.d/99-containers.conf

    # Configure subuid/subgid for cbos user
    CBOS_UID=$(id -u cbos 2>/dev/null || echo 1000)
    echo "cbos:${CBOS_UID}:65536" > /etc/subuid
    echo "cbos:${CBOS_UID}:65536" > /etc/subgid

    # Podman config for rootless
    mkdir -p /etc/containers
    cat > /etc/containers/containers.conf <<EOF
[containers]
default_capabilities = [
    "CHOWN",
    "DAC_OVERRIDE",
    "FOWNER",
    "FSETID",
    "KILL",
    "NET_BIND_SERVICE",
    "SETFCAP",
    "SETGID",
    "SETPCAP",
    "SETUID",
    "SYS_CHROOT"
]
cgroupns = "host"
log_driver = "k8s-file"
log_size_max = 10485760

[engine]
cgroup_manager = "systemd"
events_logger = "journald"
runtime = "crun"
runtime_supports_json = ["crun", "runc"]

[engine.runtimes]
crun = [
    "/usr/bin/crun",
    "/usr/libexec/podman/crun"
]
runc = [
    "/usr/bin/runc",
    "/usr/libexec/podman/runc"
]
EOF

    # Registries config
    cat > /etc/containers/registries.conf <<EOF
unqualified-search-registries = ["docker.io", "ghcr.io", "quay.io"]

[[registry]]
prefix = "docker.io"
location = "docker.io"

[[registry]]
prefix = "ghcr.io"
location = "ghcr.io"

[[registry]]
prefix = "quay.io"
location = "quay.io"
EOF

    # Policy (allow all for home server)
    cat > /etc/containers/policy.json <<EOF
{
    "default": [
        {
            "type": "insecureAcceptAnything"
        }
    ],
    "transports": {
        "docker-daemon": {
            "": [{"type": "insecureAcceptAnything"}]
        }
    }
}
EOF
}

setup_storage() {
    log "Configuring container storage..."

    # Use f2fs with overlayfs
    mkdir -p /var/lib/containers/storage

    # Configure storage driver
    cat > /etc/containers/storage.conf <<EOF
[storage]
driver = "overlay"
runroot = "/run/containers/storage"
graphroot = "/var/lib/containers/storage"
[storage.options]
additionalimagestores = []
[storage.options.overlay]
mountopt = "nodev,metacopy=on"
EOF

    # Allow external storage mount
    mkdir -p /mnt/external/docker
    ln -sfn /mnt/external/docker /var/lib/docker 2>/dev/null || true
}

setup_networking() {
    log "Configuring container networking..."

    # CNI config for podman
    mkdir -p /etc/cni/net.d
    cat > /etc/cni/net.d/87-podman-bridge.conflist <<EOF
{
    "cniVersion": "0.4.0",
    "name": "podman",
    "plugins": [
        {
            "type": "bridge",
            "bridge": "cni-podman0",
            "isGateway": true,
            "ipMasq": true,
            "hairpinMode": true,
            "ipam": {
                "type": "host-local",
                "routes": [{ "dst": "0.0.0.0/0" }],
                "ranges": [
                    [{ "subnet": "10.88.0.0/16", "gateway": "10.88.0.1" }]
                ]
            }
        },
        {
            "type": "portmap",
            "capabilities": {"portMappings": true}
        },
        {
            "type": "firewall"
        },
        {
            "type": "tuning"
        }
    ]
}
EOF

    # Enable IP forwarding
    echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-container-forwarding.conf
    echo "net.ipv6.conf.all.forwarding=1" >> /etc/sysctl.d/99-container-forwarding.conf
    sysctl -p /etc/sysctl.d/99-container-forwarding.conf
}

setup_systemd() {
    log "Setting up systemd integration..."

    # Enable podman socket for Docker API compatibility
    systemctl enable --now podman.socket 2>/dev/null || true

    # Generate systemd units for containers
    mkdir -p /etc/systemd/system/generators
    cat > /etc/systemd/system/generators/podman-generator <<'EOF'
#!/bin/bash
# Generator for podman containers
# This is handled by podman generate systemd
EOF
    chmod +x /etc/systemd/system/generators/podman-generator
}

setup_auto_update() {
    log "Setting up auto-update..."

    # Podman auto-update timer
    systemctl enable --now podman-auto-update.timer 2>/dev/null || true

    # Configure auto-update policy
    mkdir -p /etc/containers
    cat > /etc/containers/auto-update.conf <<EOF
[auto-update]
authfile = "/run/containers/0/auth.json"
interval = "24h"
retry = 3
retry_interval = "30m"
EOF
}

setup_docker_compat() {
    log "Setting up Docker CLI compatibility..."

    # docker -> podman alias
    cat > /usr/local/bin/docker <<'EOF'
#!/bin/bash
# Docker CLI compatibility wrapper
exec podman "$@"
EOF
    chmod +x /usr/local/bin/docker

    # docker-compose -> podman-compose
    cat > /usr/local/bin/docker-compose <<'EOF'
#!/bin/bash
# Docker Compose compatibility wrapper
exec podman-compose "$@"
EOF
    chmod +x /usr/local/bin/docker-compose
}

main "$@"