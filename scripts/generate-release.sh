#!/bin/bash
# CBOS Release Automation
# Builds profiles, architectures, generates checksums, signs, creates GitHub release

set -euo pipefail

VERSION="1.0.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log() { echo -e "${BLUE}[INFO]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }

# Configuration
BUILD_ROOT="/tmp/cbos-release"
OUTPUT_DIR="${OUTPUT_DIR:-$BUILD_ROOT/output}"
RELEASE_DIR="${RELEASE_DIR:-$OUTPUT_DIR/release}"
GPG_KEY_ID="${GPG_KEY_ID:-}"
GITHUB_REPO="${GITHUB_REPO:-cbos/cbos}"
RELEASE_TAG="${RELEASE_TAG:-}"
PROFILES=("ultra-lite" "server")
ARCHITECTURES=("x86_64" "aarch64")

usage() {
    cat <<EOF
CBOS Release Generator v$VERSION

Usage: $0 [OPTIONS]

Options:
  --version VER         Release version (e.g., 1.0.0)
  --tag TAG             Git tag for release (default: v<version>)
  --profiles LIST       Comma-separated profiles (default: ultra-lite,server)
  --archs LIST          Comma-separated architectures (default: x86_64,aarch64)
  --output DIR          Output directory (default: $OUTPUT_DIR)
  --release-dir DIR     Release artifacts directory (default: $RELEASE_DIR)
  --gpg-key KEYID       GPG key ID for signing
  --github-repo REPO    GitHub repository (default: $GITHUB_REPO)
  --build-only          Only build, don't create release
  --sign-only           Only sign existing artifacts
  --upload              Upload to GitHub releases (requires gh CLI)
  --draft               Create draft release
  --prerelease          Mark as pre-release
  --clean               Clean build directory first
  --help                Show this help

Examples:
  $0 --version 1.0.0 --upload
  $0 --version 1.0.0 --profiles server --archs x86_64
  $0 --sign-only --gpg-key ABC12345
  $0 --build-only --clean
EOF
}

# Clean build directory
clean_build() {
    log "Cleaning build directory..."
    rm -rf "$BUILD_ROOT"
    mkdir -p "$BUILD_ROOT" "$OUTPUT_DIR" "$RELEASE_DIR"
}

# Build single profile/arch combination
build_profile_arch() {
    local profile="$1"
    local arch="$2"

    log "Building $profile for $arch..."

    local build_dir="$BUILD_ROOT/$profile-$arch"
    mkdir -p "$build_dir"

    # Set environment for cross-compilation if needed
    export ARCH="$arch"
    export PROFILE="$profile"

    # Build kernel
    log "  Building kernel..."
    bash "$SCRIPT_DIR/build-kernel.sh" "$profile" "$build_dir/kernel" || {
        error "Kernel build failed for $profile-$arch"
        return 1
    }

    # Build rootfs
    log "  Building rootfs..."
    bash "$SCRIPT_DIR/build-rootfs.sh" "$profile" "$build_dir/rootfs" || {
        error "Rootfs build failed for $profile-$arch"
        return 1
    }

    # Create rootfs tarball
    log "  Creating rootfs tarball..."
    cd "$build_dir/rootfs"
    tar -I 'zstd -19' -cf "$OUTPUT_DIR/cbos-rootfs-$profile-$arch.tar.zst" . || {
        error "Rootfs tarball creation failed"
        return 1
    }

    # Build initramfs
    log "  Building initramfs..."
    local kernel_version=$(cat "$build_dir/kernel/version" 2>/dev/null || echo "6.6.52")
    bash "$SCRIPT_DIR/build-initramfs.sh" "$profile" "$kernel_version" "$build_dir/initramfs" || {
        error "Initramfs build failed for $profile-$arch"
        return 1
    }

    # Build ISO
    log "  Building ISO..."
    KERNEL_DIR="$build_dir/kernel" \
    INITRAMFS_DIR="$build_dir/initramfs" \
    ROOTFS_TARBALL="$OUTPUT_DIR/cbos-rootfs-$profile-$arch.tar.zst" \
        bash "$SCRIPT_DIR/build-iso.sh" "$profile" "$OUTPUT_DIR/cbos-$profile-$arch-$(date +%Y%m%d).iso" || {
        error "ISO build failed for $profile-$arch"
        return 1
    }

    # Copy kernel and initramfs to output
    cp "$build_dir/kernel/artifacts/boot/vmlinuz-cbos-$profile" "$OUTPUT_DIR/" 2>/dev/null || true
    cp "$build_dir/initramfs/initramfs-cbos-$profile" "$OUTPUT_DIR/" 2>/dev/null || true
    cp "$build_dir/initramfs/initramfs-cbos-$profile-fallback" "$OUTPUT_DIR/" 2>/dev/null || true

    # Copy DTBs for ARM64
    if [ "$arch" = "aarch64" ] && [ -d "$build_dir/kernel/artifacts/boot/dtb" ]; then
        cp -r "$build_dir/kernel/artifacts/boot/dtb" "$OUTPUT_DIR/dtb-$profile-$arch" 2>/dev/null || true
    fi

    success "Built $profile for $arch"
}

# Build dashboard
build_dashboard() {
    log "Building dashboard..."

    local dash_build="$BUILD_ROOT/dashboard"
    mkdir -p "$dash_build"

    # Copy dashboard source
    cp -r "$PROJECT_ROOT/src/dashboard"/* "$dash_build/"

    # Build Go binary for each architecture
    for arch in "${ARCHITECTURES[@]}"; do
        if command -v go >/dev/null 2>&1; then
            log "  Building dashboard for $arch..."
            cd "$dash_build"
            CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -ldflags="-s -w" -o "cbos-dashboard-$arch" . || {
                warn "Dashboard build failed for $arch"
                continue
            }

            mkdir -p "$OUTPUT_DIR/dashboard/$arch"
            cp "cbos-dashboard-$arch" "$OUTPUT_DIR/dashboard/$arch/cbos-dashboard"
            cp -r templates static "$OUTPUT_DIR/dashboard/$arch/"
        else
            log "  Go not found, skipping dashboard binary build"
            break
        fi
    done

    success "Dashboard built"
}

# Generate SHA256SUMS
generate_checksums() {
    log "Generating SHA256 checksums..."

    cd "$RELEASE_DIR"

    # Find all release artifacts
    local artifacts=(
        *.iso
        *.tar.zst
        *.img
        dashboard/*/cbos-dashboard
    )

    > SHA256SUMS
    for pattern in "${artifacts[@]}"; do
        for file in $pattern; do
            [ -f "$file" ] || continue
            sha256sum "$file" >> SHA256SUMS
        done
    done

    # Also include kernel and initramfs if present
    for file in vmlinuz-* initramfs-*; do
        [ -f "$file" ] && sha256sum "$file" >> SHA256SUMS
    done

    success "SHA256SUMS generated"
    cat SHA256SUMS
}

# Sign artifacts with GPG
sign_artifacts() {
    if [ -z "$GPG_KEY_ID" ]; then
        warn "No GPG key specified, skipping signing"
        return 0
    fi

    log "Signing artifacts with GPG key: $GPG_KEY_ID"

    cd "$RELEASE_DIR"

    for file in *.iso *.tar.zst *.img SHA256SUMS; do
        [ -f "$file" ] || continue
        log "  Signing $file..."
        gpg --default-key "$GPG_KEY_ID" --detach-sign --armor --output "$file.sig" "$file" || {
            error "Failed to sign $file"
            return 1
        }
    done

    # Sign dashboard binaries
    for arch in "${ARCHITECTURES[@]}"; do
        local dash_bin="dashboard/$arch/cbos-dashboard"
        [ -f "$dash_bin" ] || continue
        gpg --default-key "$GPG_KEY_ID" --detach-sign --armor --output "$dash_bin.sig" "$dash_bin" || true
    done

    success "All artifacts signed"
}

# Create release notes template
create_release_notes() {
    local version="$1"
    local tag="$2"

    log "Creating release notes template..."

    cat > "$RELEASE_DIR/RELEASE_NOTES.md" <<EOF
# CBOS $version

**Release Date:** $(date +%Y-%m-%d)
**Tag:** $tag

## Overview

Chromebook Server OS (CBOS) $version brings [summary of changes].

## Downloads

### Ultra-Lite Profile (2GB RAM targets)

| Architecture | Rootfs | ISO | Kernel | Initramfs |
|--------------|--------|-----|--------|-----------|
| x86_64 | [cbos-rootfs-ultra-lite-x86_64.tar.zst](cbos-rootfs-ultra-lite-x86_64.tar.zst) | [cbos-ultra-lite-x86_64-$(date +%Y%m%d).iso](cbos-ultra-lite-x86_64-$(date +%Y%m%d).iso) | [vmlinuz-cbos-ultra-lite](vmlinuz-cbos-ultra-lite) | [initramfs-cbos-ultra-lite](initramfs-cbos-ultra-lite) |
| aarch64 | [cbos-rootfs-ultra-lite-aarch64.tar.zst](cbos-rootfs-ultra-lite-aarch64.tar.zst) | [cbos-ultra-lite-aarch64-$(date +%Y%m%d).iso](cbos-ultra-lite-aarch64-$(date +%Y%m%d).iso) | [vmlinuz-cbos-ultra-lite](vmlinuz-cbos-ultra-lite) | [initramfs-cbos-ultra-lite](initramfs-cbos-ultra-lite) |

### Server Profile (4GB+ RAM targets)

| Architecture | Rootfs | ISO | Kernel | Initramfs |
|--------------|--------|-----|--------|-----------|
| x86_64 | [cbos-rootfs-server-x86_64.tar.zst](cbos-rootfs-server-x86_64.tar.zst) | [cbos-server-x86_64-$(date +%Y%m%d).iso](cbos-server-x86_64-$(date +%Y%m%d).iso) | [vmlinuz-cbos-server](vmlinuz-cbos-server) | [initramfs-cbos-server](initramfs-cbos-server) |
| aarch64 | [cbos-rootfs-server-aarch64.tar.zst](cbos-rootfs-server-aarch64.tar.zst) | [cbos-server-aarch64-$(date +%Y%m%d).iso](cbos-server-aarch64-$(date +%Y%m%d).iso) | [vmlinuz-cbos-server](vmlinuz-cbos-server) | [initramfs-cbos-server](initramfs-cbos-server) |

### Dashboard

| Architecture | Binary |
|--------------|--------|
| x86_64 | [cbos-dashboard](dashboard/x86_64/cbos-dashboard) |
| aarch64 | [cbos-dashboard](dashboard/aarch64/cbos-dashboard) |

## Verification

All artifacts are signed with GPG key: $GPG_KEY_ID

\`\`\`bash
# Verify signatures
gpg --verify cbos-rootfs-ultra-lite-x86_64.tar.zst.sig cbos-rootfs-ultra-lite-x86_64.tar.zst

# Verify checksums
sha256sum -c SHA256SUMS
\`\`\`

## Installation

See [Installation Guide](https://github.com/$GITHUB_REPO/wiki/Installation)

## Changelog

### Added
-

### Changed
-

### Fixed
-

### Security
-

## Known Issues

-

## Upgrade Notes

Run \`cbos-update check\` to check for updates, then \`cbos-update apply\` to upgrade.

---
*Generated by CBOS Release Automation*
EOF

    success "Release notes template created: $RELEASE_DIR/RELEASE_NOTES.md"
}

# Prepare release directory
prepare_release_dir() {
    local version="$1"

    log "Preparing release directory..."

    mkdir -p "$RELEASE_DIR"
    mkdir -p "$RELEASE_DIR/dashboard"

    # Copy all artifacts from output to release directory
    cp "$OUTPUT_DIR"/*.iso "$RELEASE_DIR/" 2>/dev/null || true
    cp "$OUTPUT_DIR"/*.tar.zst "$RELEASE_DIR/" 2>/dev/null || true
    cp "$OUTPUT_DIR"/vmlinuz-* "$RELEASE_DIR/" 2>/dev/null || true
    cp "$OUTPUT_DIR"/initramfs-* "$RELEASE_DIR/" 2>/dev/null || true
    cp -r "$OUTPUT_DIR"/dashboard "$RELEASE_DIR/" 2>/dev/null || true
    cp -r "$OUTPUT_DIR"/dtb-* "$RELEASE_DIR/" 2>/dev/null || true

    success "Release directory prepared: $RELEASE_DIR"
}

# Upload to GitHub releases
upload_to_github() {
    local version="$1"
    local tag="$2"
    local draft="${3:-false}"
    local prerelease="${4:-false}"

    if ! command -v gh >/dev/null 2>&1; then
        error "GitHub CLI (gh) not found. Install it to upload releases."
        return 1
    fi

    log "Uploading to GitHub releases..."

    # Check authentication
    if ! gh auth status >/dev/null 2>&1; then
        error "Not authenticated with GitHub. Run 'gh auth login' first."
        return 1
    fi

    # Create release
    local release_args=(
        "release" "create" "$tag"
        "--repo" "$GITHUB_REPO"
        "--title" "CBOS $version"
        "--notes-file" "$RELEASE_DIR/RELEASE_NOTES.md"
    )

    [ "$draft" = "true" ] && release_args+=("--draft")
    [ "$prerelease" = "true" ] && release_args+=("--prerelease")

    log "Creating GitHub release..."
    gh "${release_args[@]}" || {
        error "Failed to create GitHub release"
        return 1
    }

    # Upload artifacts
    log "Uploading artifacts..."
    cd "$RELEASE_DIR"

    for file in *.iso *.tar.zst *.img SHA256SUMS *.sig; do
        [ -f "$file" ] || continue
        log "  Uploading $file..."
        gh release upload "$tag" "$file" --repo "$GITHUB_REPO" --clobber || {
            warn "Failed to upload $file"
        }
    done

    # Upload dashboard binaries
    for arch in "${ARCHITECTURES[@]}"; do
        local dash_bin="dashboard/$arch/cbos-dashboard"
        [ -f "$dash_bin" ] || continue
        gh release upload "$tag" "$dash_bin" "$dash_bin.sig" --repo "$GITHUB_REPO" --clobber 2>/dev/null || true
    done

    success "Release uploaded to GitHub"
    log "Release URL: https://github.com/$GITHUB_REPO/releases/tag/$tag"
}

# Main
parse_args() {
    RELEASE_VERSION=""
    RELEASE_TAG=""
    BUILD_ONLY=false
    SIGN_ONLY=false
    UPLOAD=false
    DRAFT=false
    PRERELEASE=false
    CLEAN=false

    while [[ $# -gt 0 ]]; do
        case $1 in
            --version)
                RELEASE_VERSION="$2"
                shift 2
                ;;
            --tag)
                RELEASE_TAG="$2"
                shift 2
                ;;
            --profiles)
                IFS=',' read -ra PROFILES <<< "$2"
                shift 2
                ;;
            --archs)
                IFS=',' read -ra ARCHITECTURES <<< "$2"
                shift 2
                ;;
            --output)
                OUTPUT_DIR="$2"
                shift 2
                ;;
            --release-dir)
                RELEASE_DIR="$2"
                shift 2
                ;;
            --gpg-key)
                GPG_KEY_ID="$2"
                shift 2
                ;;
            --github-repo)
                GITHUB_REPO="$2"
                shift 2
                ;;
            --build-only)
                BUILD_ONLY=true
                shift
                ;;
            --sign-only)
                SIGN_ONLY=true
                shift
                ;;
            --upload)
                UPLOAD=true
                shift
                ;;
            --draft)
                DRAFT=true
                shift
                ;;
            --prerelease)
                PRERELEASE=true
                shift
                ;;
            --clean)
                CLEAN=true
                shift
                ;;
            --help)
                usage
                exit 0
                ;;
            *)
                error "Unknown option: $1"
                usage
                exit 1
                ;;
        esac
    done

    # Validate version
    if [ "$SIGN_ONLY" = false ] && [ -z "$RELEASE_VERSION" ]; then
        error "Version is required (--version)"
        exit 1
    fi

    # Default tag
    if [ -z "$RELEASE_TAG" ]; then
        RELEASE_TAG="v$RELEASE_VERSION"
    fi
}

main() {
    parse_args "$@"

    log "CBOS Release Generator v$VERSION"
    log "Version: $RELEASE_VERSION"
    log "Tag: $RELEASE_TAG"
    log "Profiles: ${PROFILES[*]}"
    log "Architectures: ${ARCHITECTURES[*]}"

    if [ "$SIGN_ONLY" = true ]; then
        log "Sign-only mode"
        prepare_release_dir "$RELEASE_VERSION"
        sign_artifacts
        success "Signing complete"
        exit 0
    fi

    [ "$CLEAN" = true ] && clean_build
    mkdir -p "$BUILD_ROOT" "$OUTPUT_DIR" "$RELEASE_DIR"

    # Build all profile/arch combinations
    for profile in "${PROFILES[@]}"; do
        for arch in "${ARCHITECTURES[@]}"; do
            build_profile_arch "$profile" "$arch" || {
                error "Build failed for $profile-$arch"
                exit 1
            }
        done
    done

    # Build dashboard
    build_dashboard

    # Prepare release directory
    prepare_release_dir "$RELEASE_VERSION"

    # Generate checksums
    generate_checksums

    # Sign artifacts
    sign_artifacts

    # Create release notes
    create_release_notes "$RELEASE_VERSION" "$RELEASE_TAG"

    if [ "$BUILD_ONLY" = true ]; then
        success "Build complete! Artifacts in $RELEASE_DIR"
        exit 0
    fi

    # Upload to GitHub
    if [ "$UPLOAD" = true ]; then
        upload_to_github "$RELEASE_VERSION" "$RELEASE_TAG" "$DRAFT" "$PRERELEASE"
    else
        log "Skipping GitHub upload (use --upload to enable)"
        log "Release artifacts ready in: $RELEASE_DIR"
    fi

    success "Release generation complete!"
}

main "$@"