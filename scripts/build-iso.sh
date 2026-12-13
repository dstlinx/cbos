#!/bin/bash
# Build CBOS bootable ISO image
# Usage: ./build-iso.sh [ultra-lite|server] [output_iso]

set -euo pipefail

PROFILE="${1:-ultra-lite}"
OUTPUT_ISO="${2:-cbos-$PROFILE-$(date +%Y%m%d).iso}"
ARCH="${ARCH:-x86_64}"
KERNEL_VERSION="${KERNEL_VERSION:-6.6.52}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="/tmp/cbos-iso-build-$PROFILE"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

main() {
    log "Building $PROFILE ISO for $ARCH"
    log "Output: $OUTPUT_ISO"

    rm -rf "$BUILD_DIR"
    mkdir -p "$BUILD_DIR"/{boot,efi,boot/grub,isolinux,EFI/BOOT}

    # Copy kernel and initramfs
    log "Copying kernel and initramfs..."
    cp "/tmp/cbos-kernel-$PROFILE/artifacts/boot/vmlinuz-cbos-$PROFILE" "$BUILD_DIR/boot/"
    cp "/tmp/cbos-initramfs-$PROFILE/initramfs-cbos-$PROFILE" "$BUILD_DIR/boot/"
    cp "/tmp/cbos-initramfs-$PROFILE/initramfs-cbos-$PROFILE-fallback" "$BUILD_DIR/boot/"

    # Copy DTBs for ARM64
    if [ "$ARCH" = "aarch64" ] && [ -d "/tmp/cbos-kernel-$PROFILE/artifacts/boot/dtb" ]; then
        cp -r "/tmp/cbos-kernel-$PROFILE/artifacts/boot/dtb" "$BUILD_DIR/boot/"
    fi

    # systemd-boot (UEFI)
    log "Setting up systemd-boot (UEFI)..."
    setup_systemd_boot

    # GRUB (BIOS/legacy)
    log "Setting up GRUB (BIOS)..."
    setup_grub

    # ISOLINUX (very old BIOS)
    log "Setting up ISOLINUX..."
    setup_isolinux

    # Rootfs
    log "Copying rootfs..."
    setup_rootfs

    # Create ISO
    log "Creating ISO image..."
    create_iso

    log "ISO created: $OUTPUT_ISO"
    log "Size: $(du -h "$OUTPUT_ISO" | cut -f1)"
}

setup_systemd_boot() {
    # systemd-boot EFI binaries
    # These would normally come from systemd-boot package
    # For now, create minimal structure
    mkdir -p "$BUILD_DIR/EFI/BOOT"

    # Create bootx64.efi placeholder (would be actual systemd-boot binary)
    cat > "$BUILD_DIR/EFI/BOOT/BOOTX64.EFI.placeholder" <<EOF
# This file should be replaced with actual systemd-boot binary:
# cp /usr/lib/systemd/boot/efi/systemd-bootx64.efi EFI/BOOT/BOOTX64.EFI
# For ARM64: systemd-bootaa64.efi -> EFI/BOOT/BOOTAA64.EFI
EOF

    # Loader configuration
    mkdir -p "$BUILD_DIR/loader/entries"
    cat > "$BUILD_DIR/loader/loader.conf" <<EOF
default  cbos-$PROFILE
timeout  3
console-mode keep
editor   no
auto-entries no
auto-firmware no
EOF

    # Kernel entry
    cat > "$BUILD_DIR/loader/entries/cbos-$PROFILE.conf" <<EOF
title   Chromebook Server OS ($PROFILE Profile)
linux   /boot/vmlinuz-cbos-$PROFILE
initrd  /boot/initramfs-cbos-$PROFILE
options root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet $(profile_kernel_args)
EOF

    # Fallback entry
    cat > "$BUILD_DIR/loader/entries/cbos-$PROFILE-fallback.conf" <<EOF
title   Chromebook Server OS ($PROFILE Profile - Fallback)
linux   /boot/vmlinuz-cbos-$PROFILE
initrd  /boot/initramfs-cbos-$PROFILE-fallback
options root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet single
EOF
}

setup_grub() {
    # GRUB configuration for BIOS boot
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

    # GRUB modules for BIOS boot
    # These would be copied from grub package
    mkdir -p "$BUILD_DIR/boot/grub/i386-pc"
    cat > "$BUILD_DIR/boot/grub/i386-pc/README" <<EOF
# GRUB BIOS modules should be copied here from:
# /usr/lib/grub/i386-pc/*.mod
# Required modules: part_gpt, part_msdos, f2fs, ext2, gzio, linux, echo, search_fs_uuid, chain
EOF
}

setup_isolinux() {
    # ISOLINUX for very old BIOS systems
    cat > "$BUILD_DIR/isolinux/isolinux.cfg" <<EOF
UI vesamenu.c32
PROMPT 0
TIMEOUT 30
DEFAULT cbos-$PROFILE

MENU TITLE CBOS Boot Menu
MENU BACKGROUND splash.png

LABEL cbos-$PROFILE
    MENU LABEL Chromebook Server OS ($PROFILE Profile)
    LINUX /boot/vmlinuz-cbos-$PROFILE
    INITRD /boot/initramfs-cbos-$PROFILE
    APPEND root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet $(profile_kernel_args)

LABEL cbos-$PROFILE-recovery
    MENU LABEL Chromebook Server OS ($PROFILE Profile - Recovery)
    LINUX /boot/vmlinuz-cbos-$PROFILE
    INITRD /boot/initramfs-cbos-$PROFILE-fallback
    APPEND root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet single
EOF

    cat > "$BUILD_DIR/isolinux/README" <<EOF
# ISOLINUX files should be copied from syslinux package:
# /usr/share/syslinux/isolinux.bin
# /usr/share/syslinux/ldlinux.c32
# /usr/share/syslinux/vesamenu.c32
# /usr/share/syslinux/libcom32.c32
# /usr/share/syslinux/libutil.c32
EOF
}

setup_rootfs() {
    # Copy rootfs tarball for installation
    ROOTFS_TARBALL="/tmp/cbos-rootfs-$PROFILE.tar.zst"
    if [ -f "$ROOTFS_TARBALL" ]; then
        cp "$ROOTFS_TARBALL" "$BUILD_DIR/cbos-rootfs-$PROFILE.tar.zst"
    else
        log "Warning: Rootfs tarball not found at $ROOTFS_TARBALL"
        touch "$BUILD_DIR/cbos-rootfs-$PROFILE.tar.zst.missing"
    fi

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
    # Use xorriso for hybrid ISO (UEFI + BIOS)
    xorriso -as mkisofs \
        -iso-level 3 \
        -full-iso9660-filenames \
        -volid "CBOS_$PROFILE" \
        -appid "Chromebook Server OS" \
        -publisher "CBOS Project" \
        -preparer "CBOS Build System" \
        -eltorito-boot boot/grub/i386-pc/eltorito.img \
        -eltorito-catalog boot/grub/boot.cat \
        -no-emul-boot \
        -boot-load-size 4 \
        -boot-info-table \
        --eltorito-alt-boot \
        -e EFI/BOOT/BOOTX64.EFI \
        -no-emul-boot \
        -isohybrid-gpt-basdat \
        -output "$OUTPUT_ISO" \
        "$BUILD_DIR" 2>&1 | tee "$BUILD_DIR/xorriso.log"
}

main "$@"