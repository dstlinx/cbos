#!/bin/bash
# Build CBOS initramfs using mkinitfs (Alpine) or dracut
# Usage: ./build-initramfs.sh [ultra-lite|server] [kernel_version] [output_dir]

set -euo pipefail

PROFILE="${1:-ultra-lite}"
KERNEL_VERSION="${2:-6.6.52}"
OUTPUT_DIR="${3:-/tmp/cbos-initramfs-$PROFILE}"
ARCH="${ARCH:-x86_64}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

# Module lists per profile
modules_ultra_lite=(
    # Storage
    f2fs nvme nvme_core
    sd_mod mmc_block
    usb_storage uas

    # Filesystems
    ext4 vfat fat

    # Network (built into kernel for ultra-lite)
    # virtio_net virtio_blk virtio_pci virtio_scsi
)

modules_server=(
    "${modules_ultra_lite[@]}"

    # Additional filesystems
    btrfs xfs cifs nfs nfsd

    # Virtualization
    virtio_net virtio_blk virtio_pci virtio_scsi
    vhost_net vhost_vsock
    kvm kvm_intel kvm_amd

    # Network
    wireguard
    xt_conntrack xt_mark xt_addrtype
    nf_conntrack nf_nat nf_defrag_ipv4 nf_defrag_ipv6
    br_netfilter

    # Hardware
    i2c_dev i2c_i801
    cros_ec cros_ec_lpc cros_ec_i2c
    intel_pstate intel_rapl
)

select_modules() {
    case "$PROFILE" in
        ultra-lite) printf '%s\n' "${modules_ultra_lite[@]}" ;;
        server) printf '%s' "${modules_server[@]}" ;;
        *) die "Unknown profile: $PROFILE" ;;
    esac
}

main() {
    log "Building $PROFILE initramfs for kernel $KERNEL_VERSION ($ARCH)"
    log "Output: $OUTPUT_DIR"

    rm -rf "$OUTPUT_DIR"
    mkdir -p "$OUTPUT_DIR"

    # Determine initramfs tool
    if command -v mkinitfs >/dev/null 2>&1; then
        build_with_mkinitfs
    elif command -v dracut >/dev/null 2>&1; then
        build_with_dracut
    else
        die "Neither mkinitfs nor dracut found. Install one."
    fi

    log "Initramfs build complete: $OUTPUT_DIR"
}

build_with_mkinitfs() {
    log "Using mkinitfs (Alpine)..."

    # Create mkinitfs config
    MKINITFS_CONF="$OUTPUT_DIR/mkinitfs.conf"
    cat > "$MKINITFS_CONF" <<EOF
# mkinitfs configuration for CBOS $PROFILE
features="base $PROFILE"
kernel_version="$KERNEL_VERSION"
arch="$ARCH"
rootdev="auto"
timeout=3
compression="zstd"
EOF

    # Create feature files
    FEATURES_DIR="$OUTPUT_DIR/features.d"
    mkdir -p "$FEATURES_DIR"

    # Base feature (always included)
    cat > "$FEATURES_DIR/base.files" <<EOF
# Base initramfs files
/sbin/init
/bin/busybox
/bin/sh
/lib/ld-musl-*.so.1
/lib/libc.musl-*.so.1
/lib/libcrypto*.so.*
/lib/libssl*.so.*
/lib/libz.so.*
/lib/libzstd.so.*
/etc/modprobe.d/*
/etc/modules.d/*
/etc/mdev.conf
/bin/mount
/bin/umount
/bin/blkid
/bin/lsblk
/sbin/fsck*
/sbin/mkfs*
/sbin/cryptsetup
/bin/dd
/bin/cat
/bin/grep
/bin/sed
/bin/awk
EOF

    # Profile-specific modules
    cat > "$FEATURES_DIR/$PROFILE.files" <<EOF
# $PROFILE profile modules
$(select_modules | while read -r mod; do
    [ -z "$mod" ] && continue
    echo "/lib/modules/$KERNEL_VERSION/kernel/**/${mod}.ko*"
done)
EOF

    # Custom init script
    cat > "$OUTPUT_DIR/init" <<'INITEOF'
#!/bin/busybox sh
# CBOS Initramfs Init Script

# Mount essential filesystems
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
mount -t tmpfs tmpfs /run

# Load modules
for mod in $(cat /etc/modules 2>/dev/null); do
    modprobe "$mod" 2>/dev/null || true
done

# Wait for root device
ROOT_DEV="${ROOT_DEV:-/dev/mmcblk0p3}"
ROOT_FSTYPE="${ROOT_FSTYPE:-f2fs}"
ROOT_FLAGS="${ROOT_FLAGS:-ro}"

echo "Waiting for root device $ROOT_DEV..."
for i in $(seq 1 30); do
    if [ -b "$ROOT_DEV" ]; then
        break
    fi
    sleep 0.5
done

# Mount root
echo "Mounting root filesystem..."
mount -t "$ROOT_FSTYPE" -o "$ROOT_FLAGS" "$ROOT_DEV" /sysroot

# Switch root
echo "Switching root..."
exec switch_root /sysroot /sbin/init
INITEOF
    chmod +x "$OUTPUT_DIR/init"

    # Build initramfs
    mkinitfs -c "$MKINITFS_CONF" -F "$FEATURES_DIR" -o "$OUTPUT_DIR/initramfs-cbos-$PROFILE" "$KERNEL_VERSION"

    # Also create fallback (with all modules)
    cat > "$FEATURES_DIR/${PROFILE}-fallback.files" <<EOF
# Fallback: all modules
/lib/modules/$KERNEL_VERSION/kernel/**/*.ko*
EOF
    mkinitfs -c "$MKINITFS_CONF" -F "$FEATURES_DIR" -o "$OUTPUT_DIR/initramfs-cbos-$PROFILE-fallback" "$KERNEL_VERSION"
}

build_with_dracut() {
    log "Using dracut..."

    # Dracut config
    DRACUT_CONF="$OUTPUT_DIR/dracut.conf"
    cat > "$DRACUT_CONF" <<EOF
# Dracut configuration for CBOS $PROFILE
hostonly="yes"
compress="zstd"
add_dracutmodules+="systemd systemd-initrd kernel-modules kernel-modules-extra rootfs-block fs-lib shutdown"
omit_dracutmodules+="network network-legacy crypt dmraid lvm mdraid multipath btrfs zfs"
install_items+="/etc/cbos/config.yaml /usr/lib/cbos/cbos-firstboot"
EOF

    # Profile-specific modules
    MODULE_FILE="$OUTPUT_DIR/cbos-$PROFILE-modules.conf"
    select_modules > "$MODULE_FILE"

    # Build initramfs
    dracut --conf "$DRACUT_CONF" \
        --kver "$KERNEL_VERSION" \
        --module-file "$MODULE_FILE" \
        --force \
        "$OUTPUT_DIR/initramfs-cbos-$PROFILE"

    # Fallback
    dracut --conf "$DRACUT_CONF" \
        --kver "$KERNEL_VERSION" \
        --no-hostonly \
        --force \
        "$OUTPUT_DIR/initramfs-cbos-$PROFILE-fallback"
}

main "$@"