#!/bin/bash
# Build a CBOS diagnostic live ISO without installing to an internal disk.
set -euo pipefail

PROFILE="${1:-ultra-lite}"
OUTPUT_ISO="${2:-cbos-$PROFILE-$(date +%Y%m%d).iso}"
ARCH="${ARCH:-x86_64}"
KERNEL_VERSION="${KERNEL_VERSION:-6.6.52}"
BUILD_ROOT="${BUILD_ROOT:-/tmp/cbos-build}"
KERNEL_DIR="${KERNEL_DIR:-$BUILD_ROOT/kernel-$PROFILE}"
ROOTFS_DIR="${ROOTFS_DIR:-$BUILD_ROOT/rootfs-$PROFILE}"
BUSYBOX_STATIC="${BUSYBOX_STATIC:-/bin/busybox.static}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "ERROR: $*" >&2; exit 1; }
case "$PROFILE" in ultra-lite|server) ;; *) die "Unknown profile: $PROFILE" ;; esac
[[ "$ARCH" == x86_64 ]] || die "Live ISO creation is supported on x86_64 only"
[[ -x "$ROOTFS_DIR/sbin/init" ]] || die "Missing target root filesystem at $ROOTFS_DIR"
[[ -x "$BUSYBOX_STATIC" ]] || die "Install busybox-static (expected $BUSYBOX_STATIC)"
[[ -s "$KERNEL_DIR/artifacts/boot/vmlinuz-cbos-$PROFILE" ]] || die "Missing target kernel"
command -v grub-mkrescue >/dev/null || die "grub-mkrescue is required"

stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
tree="$stage/iso"
ram="$stage/initramfs"
mkdir -p "$tree/boot/grub" "$ram/bin" "$ram/dev" "$ram/proc" "$ram/sys" "$ram/run" "$(dirname -- "$OUTPUT_ISO")"
cp "$KERNEL_DIR/artifacts/boot/vmlinuz-cbos-$PROFILE" "$tree/boot/vmlinuz"
install -m 0755 "$BUSYBOX_STATIC" "$ram/bin/busybox"
install -m 0755 "$SCRIPT_DIR/live-init.sh" "$ram/init"
for applet in sh mount umount mkdir readlink seq sleep switch_root cat; do
    ln -s busybox "$ram/bin/$applet"
done
(cd "$ram" && find . -print0 | cpio --null -o -H newc --owner=0:0 --quiet | gzip -9) >"$tree/boot/initramfs-live.gz"
mksquashfs "$ROOTFS_DIR" "$tree/cbos-live.squashfs" -noappend -comp zstd -processors 2 -no-progress
printf '%s\n' "$PROFILE $KERNEL_VERSION" >"$tree/CBOS-LIVE"

cat >"$tree/boot/grub/grub.cfg" <<EOF_CFG
set default=0
set timeout=3
search --no-floppy --file --set=root /CBOS-LIVE

menuentry "CBOS $PROFILE - Live USB test (no install)" {
    linux /boot/vmlinuz rdinit=/init console=ttyS0,115200n8 console=tty0
    initrd /boot/initramfs-live.gz
}
menuentry "CBOS $PROFILE - Live USB test (serial console)" {
    linux /boot/vmlinuz rdinit=/init console=tty0 console=ttyS0,115200n8
    initrd /boot/initramfs-live.gz
}
EOF_CFG
# Diagnostics go to CI, not into the directory being turned into an ISO.
grub-mkrescue --output="$OUTPUT_ISO" "$tree"
[[ -s "$OUTPUT_ISO" ]] || die "GRUB did not create an ISO at $OUTPUT_ISO"
echo "Live ISO created: $OUTPUT_ISO"
