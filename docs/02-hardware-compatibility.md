# Hardware Compatibility Matrix

## Chromebook Hardware Landscape

Chromebooks span 10+ years of hardware with significant variation in:
- CPU architecture (x86_64, ARM64, ARMv7)
- Firmware (stock ChromeOS, MrChromebox UEFI, MrChromebox RW_LEGACY, coreboot)
- Boot methods (UEFI, legacy BIOS/SeaBIOS, U-Boot/depthcharge)
- Storage (eMMC, NVMe, SATA)
- Wireless (Broadcom, Intel, Qualcomm/Atheros)

---

## Supported Device Database

### Tier 1: Full Support (Tested/Validated)

| Model (Codename) | CPU | RAM | Storage | Firmware | Boot | Status |
|------------------|-----|-----|---------|----------|------|--------|
| **Acer C720 (Peppy)** | Celeron 2955U | 2/4GB | 16/32GB eMMC | MrChromebox RW_LEGACY | SeaBIOS→GRUB | ✅ |
| **Acer C740 (Quawks)** | Celeron 3205U | 2/4GB | 16GB eMMC | MrChromebox RW_LEGACY | SeaBIOS→GRUB | ✅ |
| **Dell Chromebook 13 7310 (Lulu)** | Core i3/i5 5th gen | 4/8/16GB | 32/64GB eMMC | MrChromebox UEFI | UEFI | ✅ |
| **HP Chromebook 14 G3/G4** | Celeron N2840/N3060 | 4GB | 16/32GB eMMC | MrChromebox RW_LEGACY | SeaBIOS→GRUB | ✅ |
| **Lenovo ThinkPad 13 (Celes)** | Core i3/i5 6th gen | 4/8/16GB | 32/64GB eMMC | MrChromebox UEFI | UEFI | ✅ |
| **ASUS Flip C302 (Caroline)** | Core m3/m5 6th gen | 4/8GB | 32/64GB eMMC | MrChromebox UEFI | UEFI | ✅ |
| **Google Pixelbook (Eve)** | Core i5/i7 7th gen | 8/16GB | 128/256GB NVMe | MrChromebox UEFI | UEFI | ✅ |
| **Samsung Chromebook Plus V1 (Kevin)** | OP1 (RK3399) ARM64 | 4GB | 32GB eMMC | MrChromebox UEFI | UEFI | ✅ |

### Tier 2: Community Supported (Likely Working)

| Model (Codename) | CPU | RAM | Storage | Firmware | Boot | Notes |
|------------------|-----|-----|---------|----------|------|-------|
| Acer CB3-111/131 (Cyan/Cheza) | Celeron N2840 | 2/4GB | 16GB eMMC | RW_LEGACY | SeaBIOS→GRUB | Bay Trail |
| ASUS C202/C300 (Edgar/Guado) | Celeron N3060 | 4GB | 16/32GB eMMC | RW_LEGACY | SeaBIOS→GRUB | Braswell |
| HP Chromebook 11 G5/G6 (Kip/Auron) | Celeron N3060/N3350 | 4GB | 16/32GB eMMC | RW_LEGACY/UEFI | Both | |
| Lenovo N22/N23 (Braswell) | Celeron N3060 | 4GB | 16/32GB eMMC | RW_LEGACY | SeaBIOS→GRUB | |
| Samsung Chromebook 3 (Celes) | Celeron N3060 | 4GB | 16/32GB eMMC | RW_LEGACY | SeaBIOS→GRUB | |
| Acer R11 (Cyan) | Celeron N3150 | 4GB | 16/32GB eMMC | RW_LEGACY | SeaBIOS→GRUB | |
| ASUS Flip C100 (Vevey) | RK3288 ARMv7 | 2/4GB | 16GB eMMC | depthcharge | U-Boot | ARMv7 - limited |

### Tier 3: ARM64 Devices (Experimental)

| Model (Codename) | SoC | RAM | Storage | Firmware | Boot | Notes |
|------------------|-----|-----|---------|----------|------|-------|
| Samsung Chromebook Plus V2 (Kohaku) | OP1 (RK3399) | 4/6GB | 32/64GB eMMC | UEFI | UEFI | Mainline kernel 5.10+ |
| Lenovo Chromebook Duet (Zork) | MT8183 | 4GB | 64/128GB eMMC | UEFI | UEFI | MediaTek, limited mainline |
| HP Chromebook x2 (Kohaku) | Snapdragon 7c | 4/8GB | 64/128GB eMMC | UEFI | UEFI | Qualcomm, upstreaming |
| Acer Chromebook Spin 513 (Zork) | SC7180 | 4/8GB | 64/128GB eMMC | UEFI | UEFI | Qualcomm, upstreaming |

### Not Supported

| Category | Reason |
|----------|--------|
| ARMv7 (RK3288, Tegra K1) | 32-bit, 2GB max RAM, no mainline kernel |
| Cr-48 (Mario) | Ancient, no UEFI, limited RAM |
| Samsung Series 5 (Alex) | x86 but very old, no firmware support |
| MediaTek MT8173/MT8183 without UEFI | No standard boot path |
| Devices with soldered WiFi only (no Ethernet/USB) | Installation impossible |

---

## Firmware Compatibility Matrix

### MrChromebox Firmware Types

| Firmware Type | Devices | Boot Method | CBOS Support |
|---------------|---------|-------------|--------------|
| **UEFI (Full ROM)** | Haswell+ (2013+) | Native UEFI (systemd-boot) | ✅ Primary |
| **RW_LEGACY (SeaBIOS)** | Bay Trail, Braswell, Skylake+ | SeaBIOS → GRUB | ✅ Primary |
| **coreboot + SeaBIOS** | Older (pre-Haswell) | SeaBIOS → GRUB | ⚠️ Limited |
| **coreboot + depthcharge** | ARM Chromebooks | U-Boot script | 🔄 Experimental |

### Stock ChromeOS Firmware
- **Not supported for direct boot** - Must flash MrChromebox or use USB boot
- **Developer Mode + USB boot** - Works on all devices for installation
- **Recovery mode** - Can write USB image directly to internal storage

---

## Hardware Detection Strategy

### Pre-Install Detection Script

```bash
# Detects and reports:
# 1. CPU model, architecture, cores, flags (AES-NI, AVX, VMX/SVM)
# 2. Total RAM, memory slots
# 3. Storage devices (type, size, interface: eMMC/NVMe/SATA)
# 4. Firmware type (stock, MrChromebox UEFI, RW_LEGACY, coreboot)
# 5. Boot mode (UEFI, legacy BIOS)
# 6. Wireless chipset (vendor, driver support)
# 7. Ethernet/USB ports
# 8. ChromeOS EC (cros_ec) presence
# 9. TPM version
# 10. Battery status (for power management)
```

### Compatibility Checks

| Check | Pass Criteria | Action on Fail |
|-------|---------------|----------------|
| Architecture | x86_64 or ARM64 | Abort with message |
| RAM | ≥ 2GB | Warn, allow ultra-lite only |
| Storage | ≥ 8GB free | Abort |
| Firmware | MrChromebox or UEFI | Guide to flash firmware |
| Boot mode | UEFI or legacy BIOS | Select appropriate bootloader |
| CPU virtualization | VMX/SVM for containers | Warn, disable container module |
| Network | At least one interface | Warn, continue |

---

## Per-Component Driver Status

### WiFi Chipsets

| Chipset | Driver | Firmware | Status | Notes |
|---------|--------|----------|--------|-------|
| Intel 7260/7265/8260/8265/9260/AX200/AX201/AX210 | iwlwifi | linux-firmware | ✅ | Best support |
| Broadcom BCM4350/4354/4356/43570 | brcmfmac | linux-firmware | ✅ | Most Chromebooks |
| Broadcom BCM43224/43225/43227/43228 | brcmsmac | linux-firmware | ✅ | Older devices |
| Qualcomm QCA6174/QCA9377 | ath10k/ath11k | linux-firmware | ✅ | Some ARM devices |
| MediaTek MT7921/MT7922 | mt7921e | linux-firmware | ✅ | Newer devices |
| Realtek RTL8822C/RTL8852A/RTL8852B | rtw88/rtw89 | linux-firmware | ✅ | Some newer |

### Ethernet / USB-Ethernet

| Chipset | Driver | Status |
|---------|--------|--------|
| Realtek RTL8111/8168/8411 | r8169 | ✅ |
| Intel I210/I211/I219 | igb/e1000e | ✅ |
| ASIX AX88179/AX88178A | ax88179_178a | ✅ |
| Microchip LAN7500/LAN7800 | lan78xx | ✅ |

### Storage Controllers

| Type | Driver | Status |
|------|--------|--------|
| eMMC (SDHCI) | sdhci-pci, sdhci-acpi | ✅ |
| NVMe | nvme | ✅ |
| SATA AHCI | ahci | ✅ |
| UFS | ufs-qcom/ufshcd | ⚠️ ARM only |

### ChromeOS Specific

| Component | Driver | Status | Notes |
|-----------|--------|--------|-------|
| ChromeOS EC (cros_ec) | cros_ec, cros_ec_lpc, cros_ec_i2c | ✅ | Keyboard, battery, sensors |
| Lightbar | cros_ec_lightbar | ✅ | Pixelbook only |
| Touchpad (Cypress/Elan) | cyapa, elants_i2c | ✅ | Most devices |
| Touchscreen | atmel_mxt_ts, goodix, ilitech | ✅ | Convertible models |
| Accelerometer | cros_ec_accel, kx022a | ✅ | Tablet mode |
| Ambient light | cros_ec_als | ✅ | Auto-brightness |

---

## Installation Method by Device Class

### Class A: Modern UEFI (2017+, MrChromebox UEFI)
- **Devices:** Dell 7310, ThinkPad 13, Pixelbook, ASUS Flip C302, Samsung Plus V1/V2
- **Method:** Boot CBOS USB → Install to internal storage → systemd-boot
- **Time:** ~5 minutes

### Class B: RW_LEGACY (Bay Trail, Braswell, Skylake without UEFI)
- **Devices:** Acer C720/C740, HP 14 G3/G4, ASUS C202/C300, Lenovo N22/N23
- **Method:** Boot CBOS USB (legacy) → Install → GRUB (BIOS)
- **Requirement:** MrChromebox RW_LEGACY firmware flashed
- **Time:** ~8 minutes

### Class C: ARM64 UEFI (Snapdragon, MediaTek, RK3399)
- **Devices:** Samsung Plus V2, Lenovo Duet, HP x2, Acer Spin 513
- **Method:** Boot CBOS ARM64 USB → Install → extlinux/U-Boot
- **Status:** Experimental, requires device-specific DTB
- **Time:** ~10 minutes

### Class D: USB Boot Only (Stock Firmware, No Flash)
- **Devices:** Any Chromebook in Developer Mode
- **Method:** Enable Dev Mode → Boot CBOS USB → Run from USB / Install to external SSD
- **Limitation:** Cannot install to internal eMMC without firmware flash
- **Use case:** Testing, temporary use

---

## Known Issues & Workarounds

| Issue | Affected Devices | Workaround |
|-------|------------------|------------|
| No sound | Most (no HDA driver needed for server) | N/A - headless |
| Suspend/resume broken | Many (EC firmware) | Disable sleep: `HandleLidSwitch=ignore` |
| WiFi needs proprietary firmware | Broadcom/Qualcomm | Include `linux-firmware` in image |
| eMMC wear | All eMMC devices | Use f2fs, enable TRIM, move logs to RAM |
| Keyboard layout (Search key) | All | Map Search→Super in udev/hwdb |
| TPM not available | Some older | Use LUKS2 without TPM |
| Fan control | ThinkPad 13, Pixelbook | `thinkpad_acpi`, `pixelbook_fan` modules |
| Battery reporting | Some ARM | `cros_ec` + `acpi` |

---

## Testing Checklist Per Device

Before marking device as "Supported":

- [ ] Boots CBOS USB (UEFI or legacy)
- [ ] Installs to internal storage
- [ ] Boots installed system
- [ ] Network works (WiFi and/or Ethernet)
- [ ] SSH accessible
- [ ] Disk I/O functional (f2fs mount, TRIM)
- [ ] CPU frequency scaling works
- [ ] Temperature sensors readable
- [ ] Battery status readable
- [ ] Container runtime works (Podman hello-world)
- [ ] VPN module works (WireGuard handshake)
- [ ] Dashboard accessible via HTTPS
- [ ] Update mechanism functional
- [ ] Backup/restore works
- [ ] 24hr stress test (CPU, RAM, disk, network)

---

## Adding New Device Support

1. **Document hardware** - Run `lscpu`, `lspci -nn`, `lsusb`, `dmidecode`, `dmesg`
2. **Identify firmware path** - Check MrChromebox compatibility list
3. **Test boot** - Try CBOS live USB
4. **Create device config** - `configs/hardware/<codename>.yaml`
5. **Add kernel config fragments** - `configs/kernel/<codename>.conf`
6. **Test install** - Full install + boot
7. **Run test suite** - All checklist items
8. **Document** - Add to compatibility matrix