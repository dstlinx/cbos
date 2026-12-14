#!/bin/bash
# Build CBOS bootable ISO image
# Usage: ./build-iso.sh [ultra-lite|server] [output_iso]

set -euo pipefail

PROFILE="${1:-ultra-lite}"
OUTPUT_ISO="${2:-cbos-$PROFILE-$(date +%Y%m%d).iso}"
ARCH="${ARCH:-x86_64}"
KERNEL_VERSION="${KERNEL_VERSION:-6.6.52}"
BUILD_ROOT="${BUILD_ROOT:-/tmp/cbos-build}"
KERNEL_DIR="${KERNEL_DIR:-$BUILD_ROOT/kernel-$PROFILE}"
INITRAMFS_DIR="${INITRAMFS_DIR:-$BUILD_ROOT/initramfs-$PROFILE}"
ROOTFS_TARBALL="${ROOTFS_TARBALL:-$(dirname "$OUTPUT_ISO")/cbos-rootfs-$PROFILE.tar.zst}"

BUILD_DIR="/tmp/cbos-iso-build-$PROFILE"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

main() {
    case "$PROFILE" in
        ultra-lite|server) ;;
        *) die "Unknown profile: $PROFILE" ;;
    esac

    log "Building $PROFILE ISO for $ARCH"
    log "Output: $OUTPUT_ISO"

    rm -rf "$BUILD_DIR"
    mkdir -p "$BUILD_DIR/boot/grub"
    mkdir -p "$(dirname "$OUTPUT_ISO")"

    # Copy kernel and initramfs
    log "Copying kernel and initramfs..."
    cp "$KERNEL_DIR/artifacts/boot/vmlinuz-cbos-$PROFILE" "$BUILD_DIR/boot/"
    cp "$INITRAMFS_DIR/initramfs-cbos-$PROFILE" "$BUILD_DIR/boot/"
    cp "$INITRAMFS_DIR/initramfs-cbos-$PROFILE-fallback" "$BUILD_DIR/boot/"

    # Copy DTBs for ARM64
    if [ "$ARCH" = "aarch64" ] && [ -d "$KERNEL_DIR/artifacts/boot/dtb" ]; then
        cp -r "$KERNEL_DIR/artifacts/boot/dtb" "$BUILD_DIR/boot/"
    fi

    log "Setting up GRUB..."
    setup_grub

    # Rootfs
    log "Copying rootfs..."
    setup_rootfs

    # Create ISO
    log "Creating ISO image..."
    create_iso

    log "ISO created: $OUTPUT_ISO"
    log "Size: $(du -h "$OUTPUT_ISO" | cut -f1)"
}

setup_grub() {
    # GRUB boot menu
    cat > "$BUILD_DIR/boot/grub/grub.cfg" <<EOF
set timeout=3
set default=0
terminal_output console
terminal_input console

insmod part_gpt
insmod part_msdos
insmod f2fs
insmod ext2
insmod gzio
insmod linux
insmod echo
insmod search_fs_uuid
insmod chain

menuentry "Chromebook Server OS ($PROFILE Profile)" {
    echo "Loading CBOS $PROFILE..."
    linux /boot/vmlinuz-cbos-$PROFILE root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet $(profile_kernel_args)
    initrd /boot/initramfs-cbos-$PROFILE
}

menuentry "Chromebook Server OS ($PROFILE Profile - Recovery)" {
    echo "Loading CBOS $PROFILE (Recovery)..."
    linux /boot/vmlinuz-cbos-$PROFILE root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet single
    initrd /boot/initramfs-cbos-$PROFILE-fallback
}

submenu "Advanced Options" {
    menuentry "CBOS $PROFILE (Debug)" {
        linux /boot/vmlinuz-cbos-$PROFILE root=/dev/mmcblk0p3 rootfstype=f2fs ro debug
        initrd /boot/initramfs-cbos-$PROFILE
    }
    menuentry "CBOS $PROFILE (Single User)" {
        linux /boot/vmlinuz-cbos-$PROFILE root=/dev/mmcblk0p3 rootfstype=f2fs ro single
        initrd /boot/initramfs-cbos-$PROFILE
    }
}
EOF

}

setup_rootfs() {
    # Copy rootfs tarball for installation
    [ -f "$ROOTFS_TARBALL" ] || die "Rootfs tarball not found at $ROOTFS_TARBALL"
    cp "$ROOTFS_TARBALL" "$BUILD_DIR/cbos-rootfs-$PROFILE.tar.zst"

    # Version info
    cat > "$BUILD_DIR/VERSION" <<EOF
CBOS_VERSION=1.0.0-$PROFILE
BUILD_DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
KERNEL_VERSION=$KERNEL_VERSION
ARCH=$ARCH
PROFILE=$PROFILE
EOF
}

profile_kernel_args() {
    case "$PROFILE" in
        ultra-lite)
            echo "mitigations=off noibrs noibpb nopti nospectre_v2 nospectre_v1 l1tf=off nospec_store_bypass_disable no_stf_barrier module_blacklist=btusb,btrtl,btintel,btbcm,snd_hda_intel,snd_soc_skl,snd_soc_sst_ipc"
            ;;
        server)
            echo "cgroup_enable=memory swapaccount=1 mitigations=auto module_blacklist=btusb,btrtl,btintel,btbcm,snd_hda_intel"
            ;;
    esac
}

create_iso() {
    command -v grub-mkrescue >/dev/null 2>&1 || die "grub-mkrescue is required to create a bootable ISO"
    # Keep diagnostics in stdout/stderr, not inside the ISO staging tree.
    grub-mkrescue \
        --product-name="Chromebook Server OS" \
        --product-version="$PROFILE" \
        --output="$OUTPUT_ISO" \
        "$BUILD_DIR"
    [ -s "$OUTPUT_ISO" ] || die "GRUB did not create an ISO at $OUTPUT_ISO"
}

main "$@"