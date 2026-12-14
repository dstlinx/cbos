#!/bin/bash
# Build CBOS kernel with profile-specific configuration
# Usage: ./build-kernel.sh [ultra-lite|server] [output_dir]

set -euo pipefail

PROFILE="${1:-ultra-lite}"
OUTPUT_DIR="${2:-/tmp/cbos-kernel-$PROFILE}"
ARCH="${ARCH:-x86_64}"
KERNEL_VERSION="${KERNEL_VERSION:-6.6.52}"
JOBS="${JOBS:-$(nproc)}"
case "$ARCH" in
    x86_64) KBUILD_ARCH=x86; kernel_targets=(bzImage modules) ;;
    aarch64) KBUILD_ARCH=arm64; kernel_targets=(Image modules dtbs) ;;
    *) echo "Unsupported kernel architecture: $ARCH" >&2; exit 1 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
CONFIG_DIR="$PROJECT_ROOT/configs/kernel"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

main() {
    log "Building $PROFILE kernel $KERNEL_VERSION for $ARCH"
    log "Output: $OUTPUT_DIR"

    # Clean and create output directory
    rm -rf "$OUTPUT_DIR"
    mkdir -p "$OUTPUT_DIR"

    # Kernel source directory
    KERNEL_SRC="$OUTPUT_DIR/linux-$KERNEL_VERSION"

    # Download kernel source if needed
    if [ ! -d "$KERNEL_SRC" ]; then
        log "Downloading kernel source..."
        cd "$OUTPUT_DIR"
        wget -q "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KERNEL_VERSION.tar.xz"
        tar -xf "linux-$KERNEL_VERSION.tar.xz"
        rm "linux-$KERNEL_VERSION.tar.xz"
    fi

    cd "$KERNEL_SRC"

    # Apply ChromeOS patches
    log "Applying ChromeOS patches..."
    apply_chromeos_patches

    # Generate config
    log "Generating kernel config..."
    generate_config

    # Build kernel
    log "Building kernel (using $JOBS jobs)..."
    make -j"$JOBS" \
        ARCH="$KBUILD_ARCH" CROSS_COMPILE="${CROSS_COMPILE:-}" \
        "${kernel_targets[@]}" 2>&1 | tee "$OUTPUT_DIR/build.log"

    # Install modules
    log "Installing modules..."
    make -j"$JOBS" \
        ARCH="$KBUILD_ARCH" CROSS_COMPILE="${CROSS_COMPILE:-}" \
        INSTALL_MOD_PATH="$OUTPUT_DIR/rootfs" \
        INSTALL_MOD_STRIP=1 \
        modules_install 2>&1 | tee -a "$OUTPUT_DIR/build.log"

    # Copy artifacts
    log "Copying artifacts..."
    mkdir -p "$OUTPUT_DIR/artifacts/boot" "$OUTPUT_DIR/artifacts/lib"

    case "$ARCH" in
        x86_64)
            cp arch/x86/boot/bzImage "$OUTPUT_DIR/artifacts/boot/vmlinuz-cbos-$PROFILE"
            ;;
        aarch64)
            cp arch/arm64/boot/Image "$OUTPUT_DIR/artifacts/boot/vmlinuz-cbos-$PROFILE"
            # Copy device trees
            mkdir -p "$OUTPUT_DIR/artifacts/boot/dtb"
            cp arch/arm64/boot/dts/*/*.dtb "$OUTPUT_DIR/artifacts/boot/dtb/" 2>/dev/null || true
            ;;
    esac

    # Copy modules
    cp -a "$OUTPUT_DIR/rootfs/lib/modules" "$OUTPUT_DIR/artifacts/lib/"
    make -s ARCH="$KBUILD_ARCH" kernelrelease > "$OUTPUT_DIR/version"

    # Generate module list
    find "$OUTPUT_DIR/artifacts/lib/modules" -name "*.ko*" -type f | \
        sed 's|.*/||' | sed 's|\.ko.*||' | sort > "$OUTPUT_DIR/artifacts/modules.list"

    # Show sizes
    log "Kernel size: $(du -h "$OUTPUT_DIR/artifacts/boot/vmlinuz-cbos-$PROFILE" | cut -f1)"
    log "Modules size: $(du -sh "$OUTPUT_DIR/artifacts/lib/modules" | cut -f1)"
    log "Build complete: $OUTPUT_DIR/artifacts"
}

apply_chromeos_patches() {
    PATCH_DIR="$PROJECT_ROOT/patches/kernel"

    if [ ! -d "$PATCH_DIR" ]; then
        log "No patch directory found, skipping patches"
        return
    fi

    # Apply patches in order
    for patch in "$PATCH_DIR"/*.patch; do
        [ -f "$patch" ] || continue
        log "  Applying $(basename "$patch")..."
        patch -p1 < "$patch" || die "Failed to apply $patch"
    done

    # Also apply any profile-specific patches
    PROFILE_PATCH_DIR="$PATCH_DIR/$PROFILE"
    if [ -d "$PROFILE_PATCH_DIR" ]; then
        for patch in "$PROFILE_PATCH_DIR"/*.patch; do
            [ -f "$patch" ] || continue
            log "  Applying profile patch $(basename "$patch")..."
            patch -p1 < "$patch" || die "Failed to apply $patch"
        done
    fi
}

generate_config() {
    # Start with defconfig
    make ARCH="$KBUILD_ARCH" defconfig

    # Merge base config
    BASE_CONFIG="$CONFIG_DIR/base.conf"
    if [ -f "$BASE_CONFIG" ]; then
        log "  Merging base config..."
        scripts/kconfig/merge_config.sh -m .config "$BASE_CONFIG"
    fi

    # Merge profile config
    PROFILE_CONFIG="$CONFIG_DIR/$PROFILE.config"
    if [ -f "$PROFILE_CONFIG" ]; then
        log "  Merging $PROFILE config..."
        scripts/kconfig/merge_config.sh -m .config "$PROFILE_CONFIG"
    fi

    # Merge arch-specific config
    ARCH_CONFIG="$CONFIG_DIR/arch-$ARCH.conf"
    if [ -f "$ARCH_CONFIG" ]; then
        log "  Merging $ARCH config..."
        scripts/kconfig/merge_config.sh -m .config "$ARCH_CONFIG"
    fi

    # Finalize config (resolve dependencies)
    scripts/config --enable MODULES --enable BLK_DEV_INITRD --enable RD_GZIP \
        --enable DEVTMPFS --enable DEVTMPFS_MOUNT --enable ISO9660_FS \
        --enable F2FS_FS --enable EXT4_FS --enable VFAT_FS
    if [ "$ARCH" = x86_64 ]; then
        scripts/config --enable SCSI --enable BLK_DEV_SD --enable BLK_DEV_SR \
            --enable ATA --enable SATA_AHCI --enable ATA_PIIX \
            --enable USB_SUPPORT --enable USB --enable USB_XHCI_HCD \
            --enable USB_XHCI_PCI --enable USB_EHCI_HCD --enable USB_EHCI_PCI \
            --enable USB_STORAGE --enable HID --enable HID_GENERIC --enable USB_HID \
            --enable BLK_DEV_LOOP --enable SQUASHFS --enable SQUASHFS_ZSTD \
            --enable OVERLAY_FS --enable TMPFS --enable SERIAL_8250 \
            --enable SERIAL_8250_CONSOLE --enable EFI --enable EFI_STUB
    fi
    make ARCH="$KBUILD_ARCH" olddefconfig
    if [ "$ARCH" = x86_64 ]; then
        for symbol in USB_STORAGE BLK_DEV_SD BLK_DEV_SR ISO9660_FS BLK_DEV_LOOP SQUASHFS SQUASHFS_ZSTD OVERLAY_FS DEVTMPFS TMPFS SERIAL_8250_CONSOLE; do
            grep -qx "CONFIG_${symbol}=y" .config || die "Live boot requires CONFIG_${symbol}=y"
        done
    fi

    # Save config for reference
    cp .config "$OUTPUT_DIR/kernel-config-$PROFILE-$ARCH"

    log "Kernel config saved to $OUTPUT_DIR/kernel-config-$PROFILE-$ARCH"
}

main "$@"