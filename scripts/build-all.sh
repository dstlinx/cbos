#!/bin/bash
# Build all CBOS components
# Usage: ./build-all.sh [ultra-lite|server] [arch]

set -euo pipefail

PROFILE="${1:-ultra-lite}"
ARCH="${2:-x86_64}"
KERNEL_VERSION="${KERNEL_VERSION:-6.6.52}"
BUILD_ROOT="/tmp/cbos-build"
OUTPUT_DIR="${OUTPUT_DIR:-$BUILD_ROOT/output}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*"; exit 1; }

main() {
    log "Building CBOS $PROFILE for $ARCH"

    # Create directories
    mkdir -p "$BUILD_ROOT" "$OUTPUT_DIR"

    # Build kernel
    log "Step 1/5: Building kernel..."
    bash "$SCRIPT_DIR/build-kernel.sh" "$PROFILE" "$BUILD_ROOT/kernel-$PROFILE"

    # Build rootfs
    log "Step 2/5: Building rootfs..."
    bash "$SCRIPT_DIR/build-rootfs.sh" "$PROFILE" "$BUILD_ROOT/rootfs-$PROFILE"

    # Create rootfs tarball
    log "Creating rootfs tarball..."
    cd "$BUILD_ROOT/rootfs-$PROFILE"
    tar -I 'zstd -19' -cf "$OUTPUT_DIR/cbos-rootfs-$PROFILE.tar.zst" .

    # Build initramfs
    log "Step 3/5: Building initramfs..."
    bash "$SCRIPT_DIR/build-initramfs.sh" "$PROFILE" "$KERNEL_VERSION" "$BUILD_ROOT/initramfs-$PROFILE"

    # Build ISO
    log "Step 4/5: Building ISO..."
    bash "$SCRIPT_DIR/build-iso.sh" "$PROFILE" "$OUTPUT_DIR/cbos-$PROFILE-$(date +%Y%m%d).iso"

    # Build dashboard
    log "Step 5/5: Building dashboard..."
    build_dashboard

    # Generate checksums
    log "Generating checksums..."
    cd "$OUTPUT_DIR"
    sha256sum *.iso *.tar.zst > SHA256SUMS 2>/dev/null || true

    log "Build complete!"
    log "Output directory: $OUTPUT_DIR"
    ls -lh "$OUTPUT_DIR"
}

build_dashboard() {
    local dash_build="$BUILD_ROOT/dashboard"
    mkdir -p "$dash_build"

    # Copy dashboard source
    cp -r "$PROJECT_ROOT/src/dashboard"/* "$dash_build/"

    # Build Go binary (would need Go toolchain)
    if command -v go >/dev/null 2>&1; then
        cd "$dash_build"
        go mod download
        CGO_ENABLED=0 GOOS=linux GOARCH="$ARCH" go build -ldflags="-s -w" -o cbos-dashboard .

        # Copy to output
        mkdir -p "$OUTPUT_DIR/dashboard"
        cp cbos-dashboard "$OUTPUT_DIR/dashboard/"
        cp -r templates static "$OUTPUT_DIR/dashboard/"

        log "Dashboard binary built: $OUTPUT_DIR/dashboard/cbos-dashboard"
    else
        log "Go not found, skipping dashboard binary build"
        # Just copy source for manual build
        cp -r "$dash_build" "$OUTPUT_DIR/dashboard-src"
    fi
}

main "$@"