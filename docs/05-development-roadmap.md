# Development Roadmap

## Phase Overview

| Phase | Focus | Duration | Deliverable |
|-------|-------|----------|-------------|
| **Phase 1** | Research & Architecture | ✅ Complete | ADR, Hardware Matrix, Kernel Config, Bootloader Strategy |
| **Phase 2** | Minimal OS Build | Week 1-2 | Bootable ISO, ultra-lite profile working |
| **Phase 3** | Server Infrastructure | Week 2-3 | Containers, web, storage, VPN/proxy modules |
| **Phase 4** | AI Infrastructure | Week 3-4 | Optional AI module with hardware detection |
| **Phase 5** | Management Interface | Week 4-5 | Web dashboard + CLI |
| **Phase 6** | Installation & Distribution | Week 5-6 | Installer, updates, backup/recovery |
| **Phase 7** | Testing & Optimization | Week 6-7 | Validated images, benchmarks, docs |

---

## Phase 2: Minimal OS Build (Week 1-2)

### Goals
- Build bootable Alpine-based ISO for x86_64 and ARM64
- Ultra-lite profile: < 100MB idle RAM, SSH only
- systemd-boot (UEFI) + GRUB (legacy) working
- Hardware detection at boot
- Basic networking (DHCP, static, WiFi)

### Tasks

#### 2.1 Build System Setup
- [ ] Create `scripts/build-rootfs.sh` - builds rootfs from apk packages
- [ ] Create `scripts/build-kernel.sh` - compiles kernel with profile config
- [ ] Create `scripts/build-initramfs.sh` - generates initramfs with mkinitfs
- [ ] Create `scripts/build-iso.sh` - assembles bootable ISO
- [ ] Docker build environment for reproducible builds

#### 2.2 Package Selection (Ultra-Lite)
```bash
# Base (~40 MB)
alpine-base alpine-keys apk-tools busybox busybox-initsystem
musl musl-utils libcrypto3 libssl3 zlib zstd

# Init & Service Management
systemd systemd-sysv udev e2fsprogs

# Networking
iproute2 iptables nftables iwd wpa_supplicant dhcpcd
openssh-server openssh-client

# Storage
f2fs-tools e2fsprogs dosfstools parted util-linux

# Hardware
linux-firmware intel-ucode amd-ucode
cros-ec-utils cros-ec-dev
i2c-tools lm-sensors pciutils usbutils

# Tools
vim nano less curl wget ca-certificates
age sops (for secrets)
```

#### 2.3 Kernel Build
- [ ] Apply ChromeOS patches (cros_ec, keyboard, battery, sensors)
- [ ] Build ultra-lite config (minimal drivers, no modules)
- [ ] Build server config (containers, filesystems, more drivers)
- [ ] Sign kernels for Secure Boot (optional)

#### 2.4 Initramfs
- [ ] Modules: f2fs, nvme, sd_mod, mmc_block, usb_storage
- [ ] Scripts: hardware detection, rootfs mount, profile selection
- [ ] Compression: zstd

#### 2.5 ISO Assembly
- [ ] UEFI boot: systemd-boot + signed kernel
- [ ] Legacy boot: GRUB + kernel
- [ ] ARM64: systemd-boot + extlinux fallback
- [ ] Persistent overlay support for live testing

#### 2.6 Configuration System
- [ ] `/etc/cbos/config.yaml` schema
- [ ] `cbos-config` tool (read/write/validate)
- [ ] Profile switching (ultra-lite ↔ server)
- [ ] First-boot wizard (network, user, SSH keys)

#### 2.7 Testing
- [ ] Boot on QEMU (UEFI + BIOS)
- [ ] Boot on real hardware (Tier 1 devices)
- [ ] Verify RAM < 100MB idle
- [ ] SSH works out of box
- [ ] Network auto-configuration works

---

## Phase 3: Server Infrastructure (Week 2-3)

### Goals
- Container runtime (Podman + Docker compat)
- Web servers (Nginx, Caddy)
- Storage services (Samba, SFTP, NFS, WebDAV)
- VPN/Proxy modules (WireGuard, OpenVPN, Tailscale, Headscale, DNS filtering)

### Module Architecture
Each module: `/usr/lib/cbos/modules/<name>/`
```
module.yaml          # Metadata, dependencies, version
install.sh           # Install packages, configure services
remove.sh            # Clean removal
configure.sh         # Generate config from /etc/cbos/modules/<name>.yaml
start.sh             # Start services
stop.sh              # Stop services
status.sh            # Health check, return JSON
```

### 3.1 Containers Module
- [ ] Podman + podman-compose + docker-cli-compat
- [ ] Rootless configuration (user namespaces)
- [ ] Systemd integration: `podman generate systemd`
- [ ] Auto-update: `podman auto-update` via systemd timer
- [ ] Storage: overlayfs on f2fs, configurable graphroot
- [ ] Network: CNI plugins, rootless port forwarding

### 3.2 Web Module
- [ ] Nginx: reverse proxy, static hosting, ACME (Let's Encrypt)
- [ ] Caddy: automatic HTTPS, simpler config
- [ ] Virtual host management via dashboard
- [ ] Certificate management (auto-renewal, wildcard)

### 3.3 Storage Module
- [ ] Samba: SMB3, guest + auth shares, recycle bin
- [ ] SFTP: chrooted users, key-only auth
- [ ] NFS: v4, Kerberos optional
- [ ] WebDAV: rclone serve webdav or nginx dav
- [ ] External drive auto-mount (udev rules)

### 3.4 VPN Module
- [ ] WireGuard: kernel module, wg-quick, peer management
- [ ] OpenVPN: server + client, easy-rsa PKI
- [ ] Tailscale: tsnet for embedded, Headscale self-hosted
- [ ] Multiple profiles, auto-reconnect, kill switch
- [ ] DNS leak prevention (systemd-resolved + nftables)

### 3.5 Proxy Module
- [ ] SOCKS5: Dante or socks5-proxy
- [ ] HTTP/HTTPS: tinyproxy or squid
- [ ] DNS filtering: AdGuard Home + Pi-hole (containerized)
- [ ] ACLs, logging, upstream selection

---

## Phase 4: AI Infrastructure (Week 3-4)

### Goals
- Optional module, zero overhead when disabled
- Hardware detection for model recommendations
- Ollama + llama.cpp + Open WebUI
- CPU inference with Intel AMX/VNNI detection

### 4.1 Hardware Detection
```bash
# Detect and report:
- Total RAM (GB)
- CPU architecture (x86_64, ARM64)
- CPU features (AVX2, AVX512, AMX, VNNI, NEON, SVE)
- GPU/NPU (Intel iGPU, AMD, Qualcomm, MediaTek)
- Available storage for models
```

### 4.2 Model Recommendations
| Hardware | Recommended Models |
|----------|-------------------|
| 2GB RAM | None (disable AI) |
| 4GB RAM | tinyllama-1.1b, phi-2-2.7b (q4) |
| 8GB RAM | llama-3-8b (q4), phi-3-mini (q4), gemma-2b (q4) |
| 8GB + AVX2/AMX | llama-3-8b (q4), nemotron-3-8b |
| 16GB+ | llama-3-70b (q4), mixtral-8x7b (q4) |

### 4.3 Module Implementation
- [ ] `install.sh`: ollama, llama.cpp, open-webui (containers)
- [ ] `configure.sh`: model storage path, API bindings, auth
- [ ] `cbos ai pull <model>` - download with progress
- [ ] `cbos ai list` - show installed models + RAM usage
- [ ] `cbos ai rm <model>` - remove model
- [ ] `cbos ai serve <model>` - start inference server
- [ ] Resource limits (cpuset, memory) via systemd

### 4.4 API
- REST: `/v1/models`, `/v1/chat/completions`, `/v1/embeddings`
- Auth: JWT tokens (managed by dashboard)
- Rate limiting, request logging

---

## Phase 5: Management Interface (Week 4-5)

### 5.1 Web Dashboard (Go + HTMX)
**Backend** (`cmd/dashboard/main.go`):
- Single binary ~8 MB
- JWT auth (bcrypt password hash)
- REST API: `/api/v1/*`
- WebSocket: `/api/v1/ws` (real-time metrics)
- TLS: autocert (Let's Encrypt) or self-signed
- Runs as `cbos-dashboard` systemd service (user: cbos-dashboard)

**Frontend** (embedded in binary):
- HTMX 1.9 + Alpine.js 3.13 (~40 KB gzipped)
- Server-rendered templates (Go html/template)
- Pages: Overview, Services, Network, Storage, AI, Settings
- Real-time: CPU/RAM/disk/net via WebSocket
- Dark/light theme, mobile responsive

### 5.2 CLI (`cbos`)
```
cbos status                    # System overview
cbos dashboard                 # Open/manage dashboard
cbos install <module>          # Install module
cbos remove <module>           # Remove module
cbos services                  # List all services
cbos start <service>           # Start service
cbos stop <service>            # Stop service
cbos restart <service>         # Restart service
cbos logs <service>            # View logs (journalctl)
cbos update                    # System update
cbos backup                    # Create backup
cbos restore <backup>          # Restore backup
cbos diagnose                  # Hardware/health check
cbos hardware                  # Detailed hardware info
cbos module <name> <cmd>       # Module-specific commands
```

### 5.3 API Endpoints
| Endpoint | Method | Description |
|----------|--------|-------------|
| `/api/v1/system` | GET | CPU, RAM, disk, uptime, temps |
| `/api/v1/services` | GET | List services with status |
| `/api/v1/services/:name` | POST | start/stop/restart/enable/disable |
| `/api/v1/services/:name/logs` | GET | Recent logs |
| `/api/v1/network/interfaces` | GET/POST | Interface config |
| `/api/v1/network/vpn` | GET/POST | VPN peers, connections |
| `/api/v1/network/firewall` | GET | nftables rules |
| `/api/v1/storage/disks` | GET | Disk info, SMART |
| `/api/v1/storage/mounts` | GET/POST | Mount points |
| `/api/v1/ai/models` | GET | Installed models |
| `/api/v1/ai/models` | POST | Pull model |
| `/api/v1/ai/models/:name` | DELETE | Remove model |
| `/api/v1/ai/serve` | POST | Start inference |
| `/api/v1/modules` | GET | Available/installed modules |
| `/api/v1/modules/:name` | POST | Install/remove/configure |

---

## Phase 6: Installation & Distribution (Week 5-6)

### 6.1 Installer (`cbos-install`)
- Interactive TUI (whiptail/dialog) or CLI flags
- Hardware detection + compatibility check
- Disk selection (internal eMMC, external SSD, USB)
- Partition scheme (A/B rootfs + data)
- Profile selection (ultra-lite / server)
- Module pre-selection
- User creation + SSH key import
- Network configuration
- Bootloader installation (auto-detect)
- Progress display, error recovery

### 6.2 Update System (`cbos-update`)
- A/B rootfs atomic updates
- Download: signed tarball + checksum
- Verify: GPG signature + sha256
- Apply: extract to inactive partition, switch bootloader entry
- Rollback: automatic on boot failure (3 strikes), manual via menu
- Module updates: independent, container image pulls
- Config backup: `/etc/cbos` → `/var/lib/cbos/backups/`

### 6.3 Backup/Recovery (`cbos-backup`)
- Config backup: `/etc/cbos` (encrypted with age)
- Data backup: `/var/lib/cbos` (optional, can be large)
- Full system backup: rootfs + data (for disaster recovery)
- Restore: selective or full
- Schedule: systemd timer (daily/weekly)

### 6.4 Image Distribution
- GitHub Releases: ISO, kernel packages, rootfs tarballs
- OCI images: `ghcr.io/cbos/rootfs-ultra-lite`, `ghcr.io/cbos/rootfs-server`
- Netboot: iPXE script for network install
- Checksums: SHA256, GPG signatures
- Versioning: semver + profile suffix

---

## Phase 7: Testing & Optimization (Week 6-7)

### 7.1 Hardware Testing Matrix
| Device | Ultra-Lite | Server | Notes |
|--------|------------|--------|-------|
| Acer C720 (2GB) | ✅ | ❌ | RAM limited |
| Acer C740 (4GB) | ✅ | ✅ | |
| Dell 7310 (8GB) | ✅ | ✅ | NVMe |
| ThinkPad 13 (16GB) | ✅ | ✅ | |
| Pixelbook (16GB) | ✅ | ✅ | |
| Samsung Plus V1 (4GB ARM) | ✅ | ⚠️ | ARM64, limited containers |

### 7.2 Benchmarks
| Metric | Target (Ultra-Lite) | Target (Server) |
|--------|---------------------|-----------------|
| Idle RAM | < 100 MB | < 200 MB |
| Boot time (kernel+init) | < 3 s | < 5 s |
| Boot to SSH | < 10 s | < 15 s |
| ISO size | < 200 MB | < 400 MB |
| Install time | < 5 min | < 8 min |
| Update time | < 2 min | < 3 min |
| Container start (hello-world) | N/A | < 2 s |

### 7.3 Stress Tests
- [ ] 24hr CPU burn (stress-ng)
- [ ] 24hr RAM pressure (memtester)
- [ ] 24hr disk I/O (fio)
- [ ] 24hr network (iperf3)
- [ ] 100 container start/stop cycles
- [ ] 50 update/rollback cycles
- [ ] Power loss during update (simulate)

### 7.4 Security Hardening
- [ ] Lynis audit score > 80
- [ ] OpenSCAP scan (if applicable)
- [ ] Container escape tests
- [ ] Network penetration (nmap, nessus)
- [ ] Default credential scan

### 7.5 Documentation
- [ ] Installation guide (per device class)
- [ ] Administration guide
- [ ] Module development guide
- [ ] Troubleshooting wiki
- [ ] FAQ
- [ ] Video walkthroughs

---

## Milestone Gates

### M1: Bootable ISO (End of Phase 2)
- Boots on QEMU UEFI + BIOS
- Boots on 2+ real devices
- SSH accessible
- < 100MB RAM idle

### M2: Module System Working (End of Phase 3)
- `cbos install vpn` → WireGuard works
- `cbos install containers` → Podman runs hello-world
- `cbos install storage` → Samba share accessible
- Modules cleanly removable

### M3: Dashboard Functional (End of Phase 5)
- HTTPS dashboard accessible
- Real-time metrics update
- Service control works
- Module install via UI

### M4: Installer Complete (End of Phase 6)
- Full install to internal storage
- Bootloader survives reboot
- Update mechanism works
- Backup/restore verified

### M5: Release Candidate (End of Phase 7)
- All Tier 1 devices pass test matrix
- Benchmarks meet targets
- Security audit passes
- Documentation complete

---

## Risk Mitigation

| Risk | Probability | Impact | Mitigation |
|------|-------------|--------|------------|
| ChromeOS kernel patches don't apply cleanly | High | High | Maintain patch set per kernel version; test early |
| ARM64 device tree complexity | High | Medium | Focus x86_64 first; ARM64 as stretch goal |
| eMMC wear kills devices | Medium | High | f2fs + TRIM + RAM logs + external storage |
| MrChromebox firmware bricks device | Low | Critical | Clear warnings; recovery docs; test on spares |
| Upstream Alpine breaks musl compat | Low | Medium | Pin Alpine version; vendor critical packages |
| Secure Boot signing complexity | Medium | Low | Make optional; document disable procedure |
| Container rootless on musl issues | Medium | Medium | Test extensively; fallback to rootful |

---

## Resource Requirements

### Development Environment
- Build machine: 8+ cores, 16GB+ RAM, 100GB+ SSD
- Test devices: Minimum 3 (2GB, 4GB, 8GB RAM Chromebooks)
- CI/CD: GitHub Actions (free for public repos)
- Signing keys: GPG, Secure Boot (optional)

### External Dependencies
- Alpine Linux packages (apk)
- Linux kernel (kernel.org)
- ChromeOS patches (GalliumOS, MrChromebox)
- Go (dashboard), Rust (optional CLI components)
- Container images (Docker Hub, GHCR)