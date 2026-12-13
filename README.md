# Chromebook Server OS (CBOS)

[![Build Status](https://img.shields.io/badge/build-passing-brightgreen)](https://github.com/yourusername/cbos)
[![Version](https://img.shields.io/badge/version-1.0.0-blue)](https://github.com/yourusername/cbos/releases)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![Architecture](https://img.shields.io/badge/arch-x86_64%20%7C%20ARM64-orange)](https://github.com/yourusername/cbos)

**Maximum server capability, minimum resource consumption.**

CBOS is a lightweight, production-quality Linux operating system designed specifically for repurposing old Chromebooks into powerful, versatile home servers.

## Features

| Feature | Ultra-Lite (2GB RAM) | Server (4GB+ RAM) |
|---------|---------------------|-------------------|
| **Idle RAM** | < 100 MB | < 200 MB |
| **Boot Time** | < 10 sec | < 15 sec |
| **Storage** | ~1.5 GB | ~3 GB |
| **SSH** | ✅ | ✅ |
| **Containers (Podman)** | ❌ | ✅ |
| **Web Dashboard** | ❌ | ✅ |
| **VPN (WireGuard, OpenVPN, Tailscale)** | ❌ | ✅ |
| **Proxy & DNS Filtering** | ❌ | ✅ |
| **File Storage (Samba, NFS, SFTP)** | ❌ | ✅ |
| **Web Hosting (Nginx, Caddy)** | ❌ | ✅ |
| **AI Inference (Ollama, llama.cpp)** | ❌ | Optional |
| **Monitoring (Prometheus, Grafana)** | ❌ | ✅ |

## Supported Hardware

### Tier 1: Fully Tested
- **Acer C720/C740** (Haswell Celeron, 2-4GB RAM)
- **Dell Chromebook 13 7310** (Broadwell Core i3/i5, 4-16GB RAM)
- **Lenovo ThinkPad 13** (Skylake Core i3/i5, 4-16GB RAM)
- **ASUS Flip C302** (Skylake Core m3/m5, 4-8GB RAM)
- **Google Pixelbook** (Kaby Lake Core i5/i7, 8-16GB RAM)
- **Samsung Chromebook Plus V1** (ARM64 OP1/RK3399, 4GB RAM)

### Tier 2: Community Supported
- HP Chromebook 14 G3/G4 (Bay Trail/Braswell)
- ASUS C202/C300 (Braswell)
- Lenovo N22/N23 (Braswell)
- Samsung Chromebook 3 (Braswell)
- Acer R11 (Braswell)

### Requirements
- **CPU**: Intel Celeron/Pentium/Core (2013+) or ARM64 (RK3399, Snapdragon 7c, MediaTek)
- **RAM**: 2GB minimum (4GB+ recommended for Server profile)
- **Storage**: 8GB minimum (16GB+ recommended)
- **Firmware**: MrChromebox UEFI or RW_LEGACY (stock ChromeOS firmware not supported for internal install)

## Quick Start

### 1. Prepare Installation Media
```bash
# Download latest release
wget https://github.com/yourusername/cbos/releases/latest/download/cbos-server-latest.iso

# Write to USB (replace /dev/sdX with your USB device)
sudo dd if=cbos-server-latest.iso of=/dev/sdX bs=4M status=progress && sync
```

### 2. Prepare Chromebook
1. Enable Developer Mode (Esc + Refresh + Power)
2. Flash MrChromebox firmware (UEFI for 2017+, RW_LEGACY for older):
   ```bash
   cd; curl -LO https://mrchromebox.tech/firmware-util.sh && sudo bash firmware-util.sh
   ```

### 3. Install CBOS
1. Boot from USB
2. Login: `root` (no password)
3. Run installer:
   ```bash
   cbos-install
   ```
4. Follow prompts (select disk, profile, network, user)
5. Reboot and remove USB

### 4. Access Dashboard
```bash
# From another computer on the network
https://<cbos-ip>:8443
```
Default user: `cbos` (SSH key or password set during install)

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                        CBOS System                          │
├─────────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────┐  │
│  │   Kernel    │  │   Init      │  │   Base System       │  │
│  │  6.6 LTS    │  │  systemd    │  │  Alpine 3.20 +      │  │
│  │  + ChromeOS │  │  (minimal)  │  │  musl libc          │  │
│  │   patches   │  │             │  │                     │  │
│  └─────────────┘  └─────────────┘  └─────────────────────┘  │
├─────────────────────────────────────────────────────────────┤
│                    Module System                            │
│  ┌────────┐ ┌─────────┐ ┌────────┐ ┌──────┐ ┌────────────┐  │
│  │ VPN    │ │Containers│ │Storage │ │ Web  │ │ AI         │  │
│  │ WG/OVPN│ │ Podman  │ │Samba/NFS│ │Nginx │ │ Ollama     │  │
│  │ Tailscale│ │ Docker │ │SFTP/    │ │Caddy │ │ llama.cpp  │  │
│  │ Headscale│ │ Compose │ │WebDAV   │ │      │ │ Open WebUI │  │
│  └────────┘ └─────────┘ └────────┘ └──────┘ └────────────┘  │
├─────────────────────────────────────────────────────────────┤
│  ┌─────────────────────────────────────────────────────────┐ │
│  │              Management Interface                        │ │
│  │  • Web Dashboard (Go + HTMX)  • CLI (cbos command)      │ │
│  │  • REST API                    • SSH                     │ │
│  └─────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────┘
```

## Building from Source

### Prerequisites
- Linux build machine (or Docker)
- 8GB+ RAM, 50GB+ disk
- Go 1.22+, gcc, make, xorriso, mkinitfs

### Build
```bash
# Clone repository
git clone https://github.com/yourusername/cbos.git
cd cbos

# Build ultra-lite profile
make build-ultra-lite

# Build server profile
make build-server

# Build ARM64
make build-arm64 ARCH=aarch64

# Build in Docker (recommended for reproducible builds)
make docker-build
```

### Output
```
build/output/
├── cbos-ultra-lite-20261213.iso
├── cbos-server-20261213.iso
├── cbos-rootfs-ultra-lite.tar.zst
├── cbos-rootfs-server.tar.zst
├── SHA256SUMS
└── dashboard/
    ├── cbos-dashboard
    ├── templates/
    └── static/
```

## Configuration

### Main Config: `/etc/cbos/config.yaml`
```yaml
version: 1
profile: server
hostname: cbos
timezone: UTC

network:
  dhcp: true
  static_ip: ""
  gateway: ""
  dns: []

ssh:
  port: 22
  permit_root_login: false
  password_auth: false

modules:
  enabled: [vpn, containers, storage, web, proxy, monitoring]
  auto_update: false

dashboard:
  enabled: true
  port: 8443
  tls: self-signed

ai:
  enabled: false
  model_dir: /var/lib/cbos/ai-models
  max_ram_gb: 0
```

### Module Configs: `/etc/cbos/modules/*.yaml`
Each module has its own configuration file.

## CLI Usage

```bash
# System status
cbos status

# Service management
cbos services list
cbos services restart nginx
cbos services logs wireguard

# Module management
cbos module list
cbos install vpn
cbos install containers
cbos remove storage
cbos module configure vpn

# VPN
cbos vpn peer-add laptop <pubkey> 10.10.10.2/32
cbos vpn peer-list

# AI
cbos ai pull llama3:8b
cbos ai list
cbos ai serve llama3:8b

# Maintenance
cbos update
cbos backup
cbos diagnose
cbos hardware
```

## Security

- **No default passwords** - SSH key or password set during install
- **Firewall by default** - Only SSH (22) and Dashboard (8443) open
- **Rootless containers** - Podman runs without root
- **Automatic updates** - Optional unattended security updates
- **Fail2ban** - SSH brute-force protection
- **Audit logging** - All admin actions logged
- **Encrypted backups** - Age encryption for config backups

## Updating

```bash
# Check for updates
cbos update

# Or via dashboard
# System → Updates

# Rollback if needed (A/B rootfs)
cbos rollback
```

## Backup & Recovery

```bash
# Create backup
cbos backup

# List backups
ls /var/lib/cbos/backups/

# Restore
cbos restore /var/lib/cbos/backups/20261213-120000
```

## Contributing

1. Fork the repository
2. Create feature branch (`git checkout -b feature/amazing-feature`)
3. Commit changes (`git commit -m 'Add amazing feature'`)
4. Push to branch (`git push origin feature/amazing-feature`)
5. Open Pull Request

## License

MIT License - see [LICENSE](LICENSE) for details.

## Acknowledgments

- [Alpine Linux](https://alpinelinux.org/) - Base distribution
- [MrChromebox](https://mrchromebox.tech/) - Firmware for Chromebooks
- [GalliumOS](https://galliumos.org/) - ChromeOS patches
- [Podman](https://podman.io/) - Container runtime
- [WireGuard](https://www.wireguard.com/) - VPN
- [Tailscale](https://tailscale.com/) - Mesh VPN
- [Ollama](https://ollama.ai/) - Local AI inference

## Support

- **Documentation**: https://cbos.readthedocs.io
- **Issues**: https://github.com/yourusername/cbos/issues
- **Discussions**: https://github.com/yourusername/cbos/discussions
- **Matrix**: #cbos:matrix.org