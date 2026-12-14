#!/bin/bash
# Build the CBOS initramfs with Alpine mkinitfs.
set -euo pipefail

PROFILE="${1:-ultra-lite}"
KERNEL_VERSION="${2:-6.6.52}"
OUTPUT_DIR="${3:-/tmp/cbos-initramfs-$PROFILE}"
BUILD_ROOT="${BUILD_ROOT:-/tmp/cbos-build}"
KERNEL_DIR="${KERNEL_DIR:-$BUILD_ROOT/kernel-$PROFILE}"
ROOTFS="${ROOTFS_DIR:-$BUILD_ROOT/rootfs-$PROFILE}"
REAL_RELEASE=$(cat "$KERNEL_DIR/version")
[[ "$REAL_RELEASE" == "$KERNEL_VERSION"* ]] || {
    echo "Expected kernel $KERNEL_VERSION; found $REAL_RELEASE" >&2
    exit 1
}

mkdir -p "$ROOTFS/lib/modules" "$OUTPUT_DIR"
cp -a "$KERNEL_DIR/artifacts/lib/modules/$REAL_RELEASE" "$ROOTFS/lib/modules/"
# The kernel tree puts build/source symlinks here; the image does not need them.
rm -f "$ROOTFS/lib/modules/$REAL_RELEASE/build" "$ROOTFS/lib/modules/$REAL_RELEASE/source"

features_dir=/etc/mkinitfs/features.d
features=(base)
for feature in ata cdrom ext4 f2fs mmc nvme scsi usb virtio; do
    if [[ -f "$features_dir/$feature.modules" || -f "$features_dir/$feature.files" ]]; then
        features+=("$feature")
    fi
done
mkinitfs -b "$ROOTFS" -P "$features_dir" -F "${features[*]}" \
    -o "$OUTPUT_DIR/initramfs-cbos-$PROFILE" "$REAL_RELEASE"
# Keep the recovery menu entry usable with the same storage drivers.
cp "$OUTPUT_DIR/initramfs-cbos-$PROFILE" "$OUTPUT_DIR/initramfs-cbos-$PROFILE-fallback"
