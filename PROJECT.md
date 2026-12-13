# Chromebook Server OS (CBOS)

**Codename:** `chromeserver`  
**Tagline:** Maximum server capability, minimum resource consumption  
**Target:** Repurposing old Chromebooks into powerful, versatile home servers

---

## Project Identity

| Attribute | Value |
|-----------|-------|
| **Name** | Chromebook Server OS (CBOS) |
| **CLI Command** | `cbos` |
| **Hostname Default** | `cbos` |
| **Config Directory** | `/etc/cbos` |
| **Data Directory** | `/var/lib/cbos` |
| **Log Directory** | `/var/log/cbos` |
| **Module Directory** | `/usr/lib/cbos/modules` |
| **Web Dashboard Port** | 8443 (HTTPS) |
| **API Port** | 8444 (HTTPS) |

---

## Version Scheme

```
MAJOR.MINOR.PATCH[-PROFILE]
```

- **Profiles:** `ultra-lite`, `server`
- **Example:** `1.0.0-server`, `1.0.0-ultra-lite`

---

## Supported Architectures

| Architecture | Status | Notes |
|--------------|--------|-------|
| x86_64 (Intel/AMD) | ✅ Primary | Celeron, Pentium, Core i3/i5/i7 (1st-8th gen) |
| ARM64 (aarch64) | 🔄 Planned | ARM Chromebooks (limited support) |
| ARMhf (armv7) | ❌ Not supported | Too old, insufficient RAM |

---

## Installation Profiles

### Ultra Lite Profile
- **Target:** 2GB RAM Chromebooks
- **Idle RAM:** < 100MB
- **Services:** SSH, basic networking, systemd
- **Storage:** ~1.5GB rootfs
- **Use case:** Headless SSH-only server, router, VPN endpoint

### Server Profile
- **Target:** 4GB+ RAM Chromebooks
- **Idle RAM:** < 200MB
- **Services:** Ultra Lite + Docker/Podman, Web Dashboard, VPN/Proxy modules, monitoring
- **Storage:** ~3GB rootfs
- **Use case:** Full home server (containers, web hosting, file storage, AI inference)

---

## Module System

| Module | Profile | Description |
|--------|---------|-------------|
| `core` | Both | Base OS, networking, SSH, firewall |
| `containers` | Server | Docker/Podman, container management |
| `web` | Server | Nginx, Caddy, reverse proxy |
| `storage` | Server | Samba, SFTP, NFS, WebDAV |
| `vpn` | Server | WireGuard, OpenVPN, Tailscale, Headscale |
| `proxy` | Server | SOCKS5, HTTP/HTTPS proxy, DNS filtering |
| `ai` | Server | Ollama, llama.cpp, Open WebUI (optional) |
| `games` | Server | Minecraft, SteamCMD, game server management |
| `monitoring` | Server | Prometheus, Grafana, Uptime Kuma |
| `dashboard` | Server | Web management interface |
| `security` | Both | Fail2ban, audit, hardening |

---

## Philosophy

> **Maximum server capability with minimum resource consumption.**

Every design decision is evaluated against:
1. **RAM efficiency** - Does it fit in 2GB?
2. **CPU overhead** - Does it idle near 0%?
3. **Storage footprint** - Does it fit on 16GB eMMC?
4. **Maintenance burden** - Can it run unattended for years?
5. **Security posture** - Secure by default, no open ports