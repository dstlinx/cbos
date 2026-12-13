# Architecture Decision Record (ADR)

## ADR-001: Base Distribution Selection

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Alpine Linux** as base distribution

---

### Context

Need a minimal Linux foundation for Chromebook server OS targeting:
- 2GB-8GB RAM devices
- Small eMMC storage (16-64GB)
- Headless server workloads
- Container support (Docker/Podman)
- Long-term security updates

### Candidates Evaluated

| Criteria | Alpine Linux | Debian Minimal | Void Linux | Fedora CoreOS |
|----------|--------------|----------------|------------|---------------|
| **Base RAM (idle)** | ~25 MB | ~80 MB | ~40 MB | ~120 MB |
| **Install size** | ~130 MB | ~500 MB | ~300 MB | ~1.2 GB |
| **Package count (base)** | ~150 | ~400 | ~250 | ~500 |
| **Docker/Podman** | ✅ Excellent | ✅ Excellent | ✅ Good | ✅ Native |
| **Kernel support** | ✅ Latest LTS | ✅ Latest LTS | ✅ Latest | ✅ Latest |
| **Security updates** | ✅ 2 years LTS | ✅ 5 years LTS | ⚠️ Rolling | ✅ Auto-update |
| **ARM64 support** | ✅ Official | ✅ Official | ✅ Official | ✅ Official |
| **musl vs glibc** | musl (smaller) | glibc | glibc | glibc |
| **Learning curve** | Low | Medium | Medium | High |
| **Chromebook kernel** | ✅ Mainline | ✅ Mainline | ✅ Mainline | ✅ Mainline |

### Decision: Alpine Linux

**Rationale:**
1. **Smallest footprint** - Critical for 2GB RAM / 16GB eMMC targets
2. **musl libc** - 30-50% smaller than glibc, faster startup
3. **apk package manager** - Fastest, deterministic, reproducible builds
4. **Security-focused** - PIE/SSP by default, hardened kernel options
5. **Container-native** - Docker official image, Podman works perfectly
6. **LTS releases** - 2-year support cycle matches hardware lifecycle
7. **Simple init** - OpenRC (lighter than systemd, but we'll use systemd for compatibility)

**Trade-offs accepted:**
- musl libc: Some proprietary binaries need glibc compat layer (`gcompat`)
- Smaller package repo: Use containers for complex apps
- No systemd by default: Install `systemd` package for service management

### Implementation

```bash
# Base image: alpine:3.20 (LTS, kernel 6.6 LTS)
# Profile: ultra-lite uses alpine-base + openssh + network tools
# Profile: server adds docker, podman, systemd, web dashboard deps
```

---

## ADR-002: Init System

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **systemd** (installed on Alpine)

### Rationale
- **Container integration** - systemd-nspawn, systemd-run, cgroups v2
- **Service management** - Standard across ecosystem, dashboard expects it
- **Socket activation** - On-demand service startup saves RAM
- **Journal** - Structured logging, rotation, remote forwarding
- **Compatibility** - All server software expects systemd units

### Ultra-Lite Profile
- Minimal systemd: `systemd`, `systemd-sysv`, `udev` only
- Disable: `systemd-journald` (use busybox syslog), `systemd-resolved` (use resolv.conf)
- Target: < 100MB RAM with SSH + network

---

## ADR-003: Kernel Strategy

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Mainline LTS kernel (6.6 or 6.12) with Chromebook patches**

### Configuration Principles
- `CONFIG_EXPERT=y` - Enable fine-grained selection
- **Disable:** All GUI, sound, Bluetooth, WiFi (unless needed), unused filesystems
- **Enable:** virtio, vhost, KVM, cgroups, namespaces, WireGuard, btrfs/ext4/f2fs
- **Chromebook-specific:** ChromeOS EC, cros_ec, intel_pstate, i915, gpio

### Build Approach
1. Start with Alpine's `linux-lts` config
2. Apply `chromeos-kernel` patches from GalliumOS/MrChromebox
3. Strip to minimal config per profile
4. Sign for UEFI Secure Boot (optional)

---

## ADR-004: Bootloader Strategy

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Multi-path: systemd-boot (UEFI) + GRUB (legacy) + MrChromebox RW_LEGACY**

### Target Scenarios

| Chromebook Type | Firmware | Bootloader | Method |
|-----------------|----------|------------|--------|
| Modern (2017+) | UEFI (MrChromebox) | systemd-boot | Native UEFI |
| Haswell/Broadwell | RW_LEGACY (MrChromebox) | GRUB | SeaBIOS → GRUB |
| Older (Bay Trail) | RW_LEGACY + coreboot | GRUB | SeaBIOS → GRUB |
| ARM | U-Boot / depthcharge | extlinux | U-Boot script |
| USB Boot (any) | Any | systemd-boot/GRUB | Live ISO |

### Implementation
- Installer detects firmware type automatically
- Installs appropriate bootloader
- Creates fallback entries
- Documents recovery procedure

---

## ADR-005: Container Runtime

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Podman primary, Docker compatible**

### Rationale
- **Rootless by default** - Critical for security on shared server
- **No daemon** - Lower memory overhead (~50MB vs ~150MB)
- **systemd integration** - Native service units, auto-update
- **Docker CLI compatible** - `alias docker=podman` works
- **OCI standard** - Same images, same registries

### Docker Compatibility
- Provide `docker` symlink → `podman`
- `docker-compose` → `podman-compose` (Python) or `docker-compose` (Go plugin)
- Document differences for users

---

## ADR-006: Web Dashboard Technology

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Go backend + HTMX + Alpine.js frontend (no build step)**

### Stack
| Layer | Technology | Size | Reason |
|-------|------------|------|--------|
| API Server | Go (stdlib + chi) | ~8 MB | Single binary, fast, low RAM |
| Frontend | HTMX + Alpine.js | ~40 KB | No build, server-rendered, reactive |
| Auth | JWT + bcrypt | - | Stateless, secure |
| TLS | Go stdlib (autocert) | - | Auto HTTPS via Let's Encrypt or self-signed |

### Why Not
- **Node.js/React/Vue** - 100MB+ node_modules, build step, high RAM
- **Python/FastAPI** - 50MB+ runtime, slower startup
- **Cockpit** - 200MB+, designed for RHEL/Fedora, heavy

---

## ADR-007: Configuration Management

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Declarative YAML + shell modules**

### Structure
```
/etc/cbos/
├── config.yaml          # Main configuration
├── modules/             # Module configs
│   ├── vpn.yaml
│   ├── containers.yaml
│   └── ai.yaml
├── profiles/            # Profile definitions
│   ├── ultra-lite.yaml
│   └── server.yaml
└── secrets/             # Encrypted secrets (age/sops)
```

### Module System
- Each module: `install.sh`, `remove.sh`, `configure.sh`, `status.sh`
- Dependencies declared in `module.yaml`
- `cbos` CLI orchestrates installation order

---

## ADR-008: Storage Layout

**Date:** 2026-12-13  
**Status:** Decided  
**Decision:** **Partition scheme optimized for eMMC wear**

### Partition Layout (16GB eMMC example)
```
┌─────────────────────────────────────────────────────────────┐
│ 1. EFI System Partition     512 MB  FAT32   (UEFI boot)     │
│ 2. Boot Partition           512 MB  ext4    (kernels/initrd)│
│ 3. Rootfs A (active)        4 GB    f2fs    (OS - read-only)│
│ 4. Rootfs B (inactive)      4 GB    f2fs    (A/B updates)   │
│ 5. Data Partition           ~6 GB   f2fs    (/var/lib/cbos)  │
└─────────────────────────────────────────────────────────────┘
```

### Filesystem: f2fs
- **Designed for flash storage** - Wear leveling, TRIM support
- **Better than ext4 on eMMC** - Less write amplification
- **Compression** - `f2fs` supports inline compression (LZO/ZSTD)

### Bind Mounts for External Storage
```
/var/lib/docker     → /mnt/external/docker
/var/lib/cbos/ai    → /mnt/external/ai-models
/var/log            → /mnt/external/logs (optional)
```

---

## Summary of Key Decisions

| Decision | Choice | Impact |
|----------|--------|--------|
| Base OS | Alpine Linux 3.20 LTS | Minimal RAM/storage |
| Init | systemd (on Alpine) | Container compat, standard |
| Kernel | Mainline 6.6/6.12 LTS + ChromeOS patches | Hardware support |
| Bootloader | systemd-boot / GRUB / U-Boot | Universal Chromebook support |
| Containers | Podman (Docker-compatible) | Rootless, low overhead |
| Dashboard | Go + HTMX | ~10MB total, no build |
| Config | YAML + shell modules | Simple, auditable, git-friendly |
| Filesystem | f2fs (root + data) | eMMC longevity |
| Updates | A/B rootfs + atomic swaps | Safe, rollback capable |