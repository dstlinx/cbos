# CBOS Makefile
# Build, test, and deploy Chromebook Server OS

VERSION := 1.0.0
BUILD_DATE := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
GIT_COMMIT ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")

# Default targets
.DEFAULT_GOAL := help

# Variables
ARCH ?= x86_64
PROFILE ?= ultra-lite
KERNEL_VERSION ?= 6.6.52
OUTPUT_DIR ?= build/output
BUILD_ROOT ?= /tmp/cbos-build
GO_ARCH = $(if $(filter x86_64,$(ARCH)),amd64,$(if $(filter aarch64,$(ARCH)),arm64,$(ARCH)))
export ARCH KERNEL_VERSION BUILD_ROOT

# Tools
GO := go
DOCKER := docker
XORRISO := xorriso
MKINITFS := mkinitfs
APK := apk

# Phony targets
.PHONY: help clean kernel rootfs initramfs iso dashboard all test lint install

help: ## Show this help
	@echo "CBOS Build System"
	@echo ""
	@echo "Usage: make [target] [PROFILE=ultra-lite|server] [ARCH=x86_64|aarch64]"
	@echo ""
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2}'

# Build targets
all: kernel rootfs initramfs iso dashboard ## Build everything

kernel: ## Build kernel
	@echo "Building kernel for $(PROFILE) ($(ARCH))..."
	@mkdir -p $(BUILD_ROOT)
	@bash ./scripts/build-kernel.sh $(PROFILE) $(BUILD_ROOT)/kernel-$(PROFILE)

rootfs: kernel ## Build rootfs
	@echo "Building rootfs for $(PROFILE)..."
	@mkdir -p $(BUILD_ROOT)
	@mkdir -p $(OUTPUT_DIR)
	@bash ./scripts/build-rootfs.sh $(PROFILE) $(BUILD_ROOT)/rootfs-$(PROFILE)
	@mkdir -p $(BUILD_ROOT)/rootfs-$(PROFILE)/lib/modules
	@cp -a $(BUILD_ROOT)/kernel-$(PROFILE)/artifacts/lib/modules/. $(BUILD_ROOT)/rootfs-$(PROFILE)/lib/modules/
	@find $(BUILD_ROOT)/rootfs-$(PROFILE)/lib/modules -maxdepth 2 -type l \( -name build -o -name source \) -delete
	@tar -I 'zstd -19' -cf $(OUTPUT_DIR)/cbos-rootfs-$(PROFILE).tar.zst -C $(BUILD_ROOT)/rootfs-$(PROFILE) .

initramfs: kernel rootfs ## Build initramfs
	@echo "Building initramfs for $(PROFILE)..."
	@mkdir -p $(BUILD_ROOT)
	@bash ./scripts/build-initramfs.sh $(PROFILE) $(KERNEL_VERSION) $(BUILD_ROOT)/initramfs-$(PROFILE)

iso: kernel rootfs initramfs ## Build ISO image
	@echo "Building ISO for $(PROFILE)..."
	@mkdir -p $(OUTPUT_DIR)
	@BUILD_ROOT=$(BUILD_ROOT) ARCH=$(ARCH) KERNEL_VERSION=$(KERNEL_VERSION) bash ./scripts/build-iso.sh $(PROFILE) $(OUTPUT_DIR)/cbos-$(PROFILE)-$(shell date +%Y%m%d).iso

dashboard: ## Build dashboard
	@echo "Building dashboard..."
	@mkdir -p $(BUILD_ROOT)/dashboard
	@cp -r src/dashboard/* $(BUILD_ROOT)/dashboard/
	@cd $(BUILD_ROOT)/dashboard && $(GO) mod download && CGO_ENABLED=0 GOOS=linux GOARCH=$(GO_ARCH) $(GO) build -ldflags="-s -w -X main.Version=$(VERSION) -X main.BuildDate=$(BUILD_DATE) -X main.GitCommit=$(GIT_COMMIT)" -o cbos-dashboard .
	@mkdir -p $(OUTPUT_DIR)/dashboard
	@cp $(BUILD_ROOT)/dashboard/cbos-dashboard $(OUTPUT_DIR)/dashboard/
	@cp -r src/dashboard/templates src/dashboard/static $(OUTPUT_DIR)/dashboard/

# Combined build
build-ultra-lite:
	$(MAKE) all PROFILE=ultra-lite

build-server:
	$(MAKE) all PROFILE=server

build-arm64:
	$(MAKE) all ARCH=aarch64

# Docker build
docker-build: ## Build in Docker container
	$(DOCKER) build -t cbos-builder -f Dockerfile.builder .
	$(DOCKER) run --rm -v $(PWD):/build cbos-builder make all

# Testing
test: ## Run tests
	@echo "Running tests..."
	@bash ./scripts/test.sh

test-unit: ## Run unit tests
	@echo "Running unit tests..."
	@./scripts/test-unit.sh

test-integration: ## Run integration tests
	@echo "Running integration tests..."
	@./scripts/test-integration.sh

lint: ## Run linters
	@echo "Running linters..."
	@shellcheck scripts/*.sh src/**/*.sh 2>/dev/null || true
	@$(GO) vet ./src/dashboard/... 2>/dev/null || true

# Installation
install: ## Install to target device (requires TARGET_DEVICE)
	@if [ -z "$(TARGET_DEVICE)" ]; then echo "Error: TARGET_DEVICE required"; exit 1; fi
	@./src/installer/cbos-install -d $(TARGET_DEVICE) -p $(PROFILE)

install-interactive: ## Interactive installation
	@./src/installer/cbos-install -p $(PROFILE)

# Development
dev-shell: ## Start development shell with tools
	@$(DOCKER) run --rm -it -v $(PWD):/build -w /build alpine:3.20 sh

# Cleanup
clean: ## Clean build artifacts
	@rm -rf $(BUILD_ROOT) $(OUTPUT_DIR)
	@echo "Cleaned build artifacts"

clean-all: ## Clean everything including downloaded sources
	@rm -rf $(BUILD_ROOT) $(OUTPUT_DIR) /tmp/cbos-*
	@echo "Cleaned all artifacts"

# Release
release: ## Create release artifacts
	@echo "Creating release $(VERSION)..."
	@mkdir -p $(OUTPUT_DIR)/release
	@cp $(OUTPUT_DIR)/cbos-*.iso $(OUTPUT_DIR)/cbos-*.tar.zst $(OUTPUT_DIR)/release/ 2>/dev/null || true
	@cd $(OUTPUT_DIR)/release && sha256sum * > SHA256SUMS
	@echo "Release artifacts in $(OUTPUT_DIR)/release/"

sign: ## Sign release artifacts (requires GPG key)
	@cd $(OUTPUT_DIR)/release && gpg --detach-sign --armor SHA256SUMS
	@for f in *.iso *.tar.zst; do gpg --detach-sign --armor $$f; done

# QEMU testing
qemu-uefi: ## Test ISO in QEMU (UEFI)
	@qemu-system-x86_64 -bios /usr/share/ovmf/OVMF.fd -cdrom $(OUTPUT_DIR)/cbos-$(PROFILE)-*.iso -m 1G -enable-kvm

qemu-bios: ## Test ISO in QEMU (BIOS)
	@qemu-system-x86_64 -cdrom $(OUTPUT_DIR)/cbos-$(PROFILE)-*.iso -m 1G -enable-kvm

# Documentation
docs: ## Generate documentation
	@echo "Generating docs..."
	@mkdir -p docs/generated
	@./scripts/generate-docs.sh

serve-docs: ## Serve documentation locally
	@cd docs && python3 -m http.server 8000