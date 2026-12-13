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
    alpine-base alpine-keys apk-tools busybox busybox-initsystem
    musl musl-utils libcrypto3 libssl3 zlib zstd

    # Init & service management (systemd on Alpine)
    systemd systemd-sysv udev e2fsprogs

    # Networking
    iproute2 iptables nftables iwd wpa_supplicant dhcpcd
    openssh-server openssh-client

    # Storage
    f2fs-tools e2fsprogs dosfstools parted util-linux

    # Hardware support
    linux-firmware intel-ucode amd-ucode
    cros-ec-utils cros-ec-dev
    i2c-tools lm-sensors pciutils usbutils

    # Essentials
    vim nano less curl wget ca-certificates
    age sops

    # CBOS specific
    cbos-config
)

packages_server=(
    "${packages_ultra_lite[@]}"

    # Containers
    podman podman-compose docker-cli docker-compose
    containernetworking-plugins
    slirp4netns fuse-overlayfs

    # Web servers
    nginx caddy

    # Storage services
    samba openssh-server-sftp nfs-utils davfs2 rclone

    # VPN/Proxy
    wireguard-tools openvpn easy-rsa
    tailscale headscale
    dante-server tinyproxy
    adguard-home pihole

    # Monitoring
    prometheus node-exporter grafana
    uptime-kuma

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

    # Initialize APK database
    log "Initializing APK database..."
    apk add --root "$APK_ROOT" --arch "$ALPINE_ARCH" \
        --repositories-file /dev/null \
        --initdb alpine-keys

    # Add repositories
    cat > "$APK_ROOT/etc/apk/repositories" <<EOF
${ALPINE_REPO}/v${ALPINE_VERSION}/main
${ALPINE_REPO}/v${ALPINE_VERSION}/community
EOF

    # Install packages
    log "Installing packages..."
    select_packages | while read -r pkg; do
        [ -z "$pkg" ] && continue
        log "  Installing: $pkg"
        apk add --root "$APK_ROOT" --arch "$ALPINE_ARCH" \
            --repositories-file "$APK_ROOT/etc/apk/repositories" \
            --cache-dir "$APK_CACHE_DIR" \
            --no-progress "$pkg" || die "Failed to install $pkg"
    done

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

    # Enable services
    log "Enabling services..."
    for svc in sshd iwd dhcpcd systemd-networkd systemd-resolved; do
        mkdir -p "$APK_ROOT/etc/systemd/system/multi-user.target.wants"
        ln -sf "/usr/lib/systemd/system/$svc.service" \
            "$APK_ROOT/etc/systemd/system/multi-user.target.wants/$svc.service" 2>/dev/null || true
    done

    # Profile-specific configuration
    case "$PROFILE" in
        ultra-lite)
            # Disable journal persistence, use volatile
            mkdir -p "$APK_ROOT/etc/systemd/journald.conf.d"
            cat > "$APK_ROOT/etc/systemd/journald.conf.d/volatile.conf" <<EOF
[Journal]
Storage=volatile
RuntimeMaxUse=10M
EOF
            ;;
        server)
            # Enable persistent journal
            mkdir -p "$APK_ROOT/etc/systemd/journald.conf.d"
            cat > "$APK_ROOT/etc/systemd/journald.conf.d/persistent.conf" <<EOF
[Journal]
Storage=persistent
SystemMaxUse=50M
RuntimeMaxUse=20M
EOF
            ;;
    esac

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

    # Create cbos user (for dashboard, non-root services)
    log "Creating cbos user..."
    chroot "$APK_ROOT" adduser -D -s /bin/sh -G wheel cbos 2>/dev/null || true
    chroot "$APK_ROOT" passwd -u cbos 2>/dev/null || true

    # Sudo for cbos user (wheel group)
    echo "%wheel ALL=(ALL) NOPASSWD: ALL" > "$APK_ROOT/etc/sudoers.d/wheel"
    chmod 440 "$APK_ROOT/etc/sudoers.d/wheel"

    # First-boot service
    mkdir -p "$APK_ROOT/usr/lib/systemd/system"
    cat > "$APK_ROOT/usr/lib/systemd/system/cbos-firstboot.service" <<EOF
[Unit]
Description=CBOS First Boot Configuration
Before=network-online.target
Wants=network-online.target
ConditionPathExists=!/etc/cbos/.initialized

[Service]
Type=oneshot
ExecStart=/usr/lib/cbos/cbos-firstboot
RemainAfterExit=yes
StandardOutput=journal+console

[Install]
WantedBy=multi-user.target
EOF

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

# Generate machine-id if missing
if [ ! -f /etc/machine-id ]; then
    systemd-machine-id-setup
fi

# Regenerate SSL certs for dashboard if enabled
if grep -q "dashboard.*enabled.*true" "$CONFIG_FILE" 2>/dev/null; then
    /usr/lib/cbos/generate-dashboard-certs 2>/dev/null || true
fi

# Mark initialized
touch "$INIT_MARKER"
echo "CBOS first boot complete"
EOF
    chmod +x "$APK_ROOT/usr/lib/cbos/cbos-firstboot"

    # Enable firstboot service
    mkdir -p "$APK_ROOT/etc/systemd/system/multi-user.target.wants"
    ln -sf "/usr/lib/systemd/system/cbos-firstboot.service" \
        "$APK_ROOT/etc/systemd/system/multi-user.target.wants/cbos-firstboot.service"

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