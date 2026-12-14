#!/bin/bash
# Build CBOS rootfs from Alpine packages
# Usage: ./build-rootfs.sh [ultra-lite|server] [output_dir]

set -euo pipefail

PROFILE="${1:-ultra-lite}"
OUTPUT_DIR="${2:-/tmp/cbos-rootfs-$PROFILE}"
ARCH="${ARCH:-x86_64}"
ALPINE_VERSION="${ALPINE_VERSION:-3.20}"
ALPINE_REPO="${ALPINE_REPO:-https://dl-cdn.alpinelinux.org/alpine}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

# Package lists per profile
packages_ultra_lite=(
    # Base system
    alpine-base alpine-keys apk-tools busybox openrc
    musl musl-utils libcrypto3 libssl3 zlib zstd

    # Init and first-boot tooling
    bash sudo eudev e2fsprogs

    # Networking
    iproute2 iptables nftables iwd wpa_supplicant dhcpcd
    openssh-server openssh-client

    # Storage
    f2fs-tools e2fsprogs dosfstools parted util-linux

    # Hardware support
    linux-firmware intel-ucode amd-ucode
    i2c-tools lm-sensors pciutils usbutils

    # Essentials
    vim nano less curl wget ca-certificates
    age sops

)

packages_server=(
    "${packages_ultra_lite[@]}"

    # Containers
    podman podman-compose docker-cli docker-compose
    cni-plugins
    slirp4netns fuse-overlayfs

    # Web servers
    nginx caddy

    # Storage services
    samba openssh-sftp-server nfs-utils davfs2 rclone

    # VPN/Proxy
    wireguard-tools openvpn easy-rsa
    tailscale
    dante-server tinyproxy

    # Monitoring
    prometheus prometheus-node-exporter grafana

    # Additional tools
    htop iotop iftop nethogs
    btop ncdu jq yq
    tmux screen

    # Build tools (for modules that compile)
    build-base linux-headers
)

select_packages() {
    case "$PROFILE" in
        ultra-lite) printf '%s\n' "${packages_ultra_lite[@]}" ;;
        server) printf '%s\n' "${packages_server[@]}" ;;
        *) die "Unknown profile: $PROFILE" ;;
    esac
}

main() {
    log "Building $PROFILE rootfs for $ARCH"
    log "Output: $OUTPUT_DIR"

    # Clean and create output directory
    rm -rf "$OUTPUT_DIR"
    mkdir -p "$OUTPUT_DIR"

    # Determine Alpine architecture
    case "$ARCH" in
        x86_64) ALPINE_ARCH="x86_64" ;;
        aarch64) ALPINE_ARCH="aarch64" ;;
        *) die "Unsupported arch: $ARCH" ;;
    esac

    # APK configuration
    APK_ROOT="$OUTPUT_DIR"
    APK_CACHE_DIR="/var/cache/apk/$ALPINE_ARCH"
    mkdir -p "$APK_CACHE_DIR"

    # Use the builder's Alpine signing keys for the initial installation.
    mkdir -p "$APK_ROOT/etc/apk/keys"
    cp /etc/apk/keys/*.pub "$APK_ROOT/etc/apk/keys/"
    cat > "$APK_ROOT/etc/apk/repositories" <<EOF
${ALPINE_REPO}/v${ALPINE_VERSION}/main
${ALPINE_REPO}/v${ALPINE_VERSION}/community
EOF
    mapfile -t packages < <(select_packages)
    apk add --root "$APK_ROOT" --arch "$ALPINE_ARCH" --initdb \
        --repositories-file "$APK_ROOT/etc/apk/repositories" \
        --cache-dir "$APK_CACHE_DIR" --no-progress "${packages[@]}"

    # Configure system
    log "Configuring system..."

    # Hostname
    echo "cbos" > "$APK_ROOT/etc/hostname"

    # Hosts
    cat > "$APK_ROOT/etc/hosts" <<EOF
127.0.0.1   localhost cbos
::1         localhost cbos
EOF

    # Network interfaces (DHCP by default)
    mkdir -p "$APK_ROOT/etc/network"
    cat > "$APK_ROOT/etc/network/interfaces" <<EOF
auto lo
iface lo inet loopback

auto eth0
iface eth0 inet dhcp

# WiFi will be configured by iwd
EOF

    # SSH configuration
    mkdir -p "$APK_ROOT/etc/ssh"
    cat > "$APK_ROOT/etc/ssh/sshd_config" <<EOF
Port 22
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
PermitEmptyPasswords no
ChallengeResponseAuthentication no
UsePAM yes
X11Forwarding no
PrintMotd no
AcceptEnv LANG LC_*
Subsystem sftp internal-sftp
EOF

    # Alpine/OpenRC service registration; only link installed scripts.
    mkdir -p "$APK_ROOT/etc/runlevels/default" "$APK_ROOT/etc/runlevels/boot"
    for svc in bootmisc hostname sysctl; do
        if [ -x "$APK_ROOT/etc/init.d/$svc" ]; then
            ln -snf "/etc/init.d/$svc" "$APK_ROOT/etc/runlevels/boot/$svc"
        fi
    done
    for svc in networking sshd; do
        if [ -x "$APK_ROOT/etc/init.d/$svc" ]; then
            ln -snf "/etc/init.d/$svc" "$APK_ROOT/etc/runlevels/default/$svc"
        fi
    done

    # CBOS configuration directory
    mkdir -p "$APK_ROOT/etc/cbos"
    cat > "$APK_ROOT/etc/cbos/config.yaml" <<EOF
# CBOS Configuration
version: 1
profile: $PROFILE
hostname: cbos
timezone: UTC
locale: en_US.UTF-8

network:
  dhcp: true
  static_ip: ""
  gateway: ""
  dns: []

ssh:
  port: 22
  permit_root_login: false
  password_auth: false

storage:
  data_dir: /var/lib/cbos
  log_dir: /var/log/cbos
  external_mounts: []

modules:
  enabled: []
  auto_update: false

dashboard:
  enabled: false
  port: 8443
  tls: self-signed

ai:
  enabled: false
  model_dir: /var/lib/cbos/ai-models
  max_ram_gb: 0
EOF

    # The installer creates and configures the login account.
    mkdir -p "$APK_ROOT/etc/sudoers.d"

    # First-boot service
    mkdir -p "$APK_ROOT/usr/lib/cbos"
    cat > "$APK_ROOT/usr/lib/cbos/cbos-firstboot" <<'EOF'
#!/bin/bash
# CBOS First Boot Configuration
set -euo pipefail

CONFIG_FILE="/etc/cbos/config.yaml"
INIT_MARKER="/etc/cbos/.initialized"

# Generate SSH host keys if missing
for key_type in rsa ed25519 ecdsa; do
    key_file="/etc/ssh/ssh_host_${key_type}_key"
    if [ ! -f "$key_file" ]; then
        ssh-keygen -t "$key_type" -f "$key_file" -N "" < /dev/null
    fi
done

# Regenerate SSL certs for dashboard if enabled
if grep -q "dashboard.*enabled.*true" "$CONFIG_FILE" 2>/dev/null; then
    /usr/lib/cbos/generate-dashboard-certs 2>/dev/null || true
fi

# Mark initialized
touch "$INIT_MARKER"
echo "CBOS first boot complete"
EOF
    chmod +x "$APK_ROOT/usr/lib/cbos/cbos-firstboot"

    # Run host-key setup before sshd, then let the marker skip later boots.
    cat > "$APK_ROOT/etc/init.d/cbos-firstboot" <<'EOF'
#!/sbin/openrc-run
description="CBOS first boot setup"
command="/usr/lib/cbos/cbos-firstboot"
depend() {
    before sshd
}
EOF
    chmod +x "$APK_ROOT/etc/init.d/cbos-firstboot"
    ln -snf /etc/init.d/cbos-firstboot "$APK_ROOT/etc/runlevels/default/cbos-firstboot"

    # Kernel command line defaults
    mkdir -p "$APK_ROOT/etc/kernel/cmdline.d"
    case "$PROFILE" in
        ultra-lite)
            echo "mitigations=off noibrs noibpb nopti nospectre_v2 nospectre_v1 l1tf=off nospec_store_bypass_disable no_stf_barrier module_blacklist=btusb,btrtl,btintel,btbcm,snd_hda_intel,snd_soc_skl,snd_soc_sst_ipc quiet" \
                > "$APK_ROOT/etc/kernel/cmdline.d/cbos.conf"
            ;;
        server)
            echo "cgroup_enable=memory swapaccount=1 mitigations=auto module_blacklist=btusb,btrtl,btintel,btbcm,snd_hda_intel quiet" \
                > "$APK_ROOT/etc/kernel/cmdline.d/cbos.conf"
            ;;
    esac

    # fstab (will be updated by installer)
    cat > "$APK_ROOT/etc/fstab" <<EOF
# CBOS fstab - updated by installer
# <device>  <mount>  <type>  <options>  <dump>  <pass>
EOF

    # Clean up
    log "Cleaning up..."
    rm -rf "$APK_ROOT/var/cache/apk/"*
    rm -rf "$APK_ROOT/tmp/"*
    rm -rf "$APK_ROOT/var/tmp/"*

    # Show size
    SIZE=$(du -sh "$APK_ROOT" | cut -f1)
    log "Rootfs size: $SIZE"
    log "Build complete: $OUTPUT_DIR"
}

main "$@"