# CBOS Builder Docker Image
# Multi-stage build for reproducible builds

# Stage 1: Base builder with all tools
FROM alpine:3.20 AS builder

# Install build dependencies
RUN apk add --no-cache \
    build-base \
    busybox-static \
    gzip \
    bison \
    flex \
    gmp-dev \
    mpc1-dev \
    mpfr-dev \
    pahole \
    tar \
    findutils \
    mtools \
    linux-headers \
    git \
    wget \
    curl \
    bash \
    xorriso \
    syslinux \
    grub-efi \
    grub-bios \
    dosfstools \
    e2fsprogs \
    f2fs-tools \
    parted \
    util-linux \
    zstd \
    bc \
    jq \
    yq \
    go \
    openssl \
    gnupg \
    squashfs-tools \
    mkinitfs \
    kmod \
    cpio \
    xz \
    lz4 \
    zlib-dev \
    openssl-dev \
    ncurses-dev \
    elfutils-dev \
    perl \
    python3 \
    py3-yaml

# Install shellcheck for linting
RUN apk add --no-cache shellcheck

# Set up build environment
ENV KERNEL_VERSION=6.6.52
ENV ALPINE_VERSION=3.20
ENV ARCH=x86_64

WORKDIR /build

# Copy build scripts
COPY scripts/ /build/scripts/
COPY src/ /build/src/
COPY Makefile /build/
COPY PROJECT.md /build/

# Make scripts executable
RUN chmod +x /build/scripts/*.sh /build/src/installer/cbos-install /build/src/cli/cbos /build/src/core/hardware-detect.sh /build/src/modules/*/install.sh /build/src/modules/*/remove.sh /build/src/modules/*/configure.sh /build/src/modules/*/status.sh

# Default command
CMD ["/bin/bash"]