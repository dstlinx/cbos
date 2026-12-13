# Bootloader Strategy

## Overview

Chromebooks require different bootloaders depending on:
1. **Firmware type** (Stock, MrChromebox UEFI, MrChromebox RW_LEGACY, coreboot)
2. **Architecture** (x86_64, ARM64)
3. **Boot mode** (UEFI native, Legacy BIOS/SeaBIOS, U-Boot/depthcharge)

CBOS installer auto-detects and installs the correct bootloader.

---

## Bootloader Matrix

| Device Class | Firmware | Architecture | Bootloader | Config Location |
|--------------|----------|--------------|------------|-----------------|
| Modern (2017+) | MrChromebox UEFI | x86_64 | **systemd-boot** | `/boot/efi/loader/entries/` |
| Haswell/Broadwell | MrChromebox UEFI | x86_64 | **systemd-boot** | `/boot/efi/loader/entries/` |
| Bay Trail/Braswell | MrChromebox RW_LEGACY | x86_64 | **GRUB 2** (BIOS) | `/boot/grub/grub.cfg` |
| Older coreboot | coreboot + SeaBIOS | x86_64 | **GRUB 2** (BIOS) | `/boot/grub/grub.cfg` |
| ARM64 (Snapdragon/RK3399) | MrChromebox UEFI | ARM64 | **systemd-boot** | `/boot/efi/loader/entries/` |
| ARM64 (MediaTek) | U-Boot | ARM64 | **extlinux** | `/boot/extlinux/extlinux.conf` |
| USB Installer (any) | Any | x86_64/ARM64 | **systemd-boot + GRUB** | Both |

---

## systemd-boot (UEFI) - Primary

### Why systemd-boot?
- **Tiny** (~200 KB vs GRUB's ~3 MB)
- **Fast** - No menu parsing, direct EFI stub boot
- **Simple** - Text config files, no scripting language
- **Atomic updates** - A/B kernel entries, automatic fallback
- **UEFI native** - No CSM/legacy baggage
- **Alpine compatible** - `systemd-boot` package available

### Installation
```bash
# Detect UEFI
if [ -d /sys/firmware/efi ]; then
    bootctl --path=/boot/efi install
fi
```

### Entry Configuration (`/boot/efi/loader/entries/cbos-<profile>.conf`)
```ini
title   Chromebook Server OS (Server Profile)
linux   /vmlinuz-cbos-server
initrd  /initramfs-cbos-server
options root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet cgroup_enable=memory swapaccount=1

title   Chromebook Server OS (Server Profile - Fallback)
linux   /vmlinuz-cbos-server
initrd  /initramfs-cbos-server-fallback
options root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet cgroup_enable=memory swapaccount=1 single

title   Chromebook Server OS (Ultra-Lite Profile)
linux   /vmlinuz-cbos-ultra-lite
initrd  /initramfs-cbos-ultra-lite
options root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet mitigations=off
```

### Loader Config (`/boot/efi/loader/loader.conf`)
```ini
default  cbos-server
timeout  3
console-mode keep
editor   no
auto-entries no
auto-firmware no
```

### A/B Kernel Updates
```
Entry A (active):  cbos-server.conf      → vmlinuz-cbos-server, initramfs-cbos-server
Entry B (standby): cbos-server-fallback.conf → vmlinuz-cbos-server.prev, initramfs-cbos-server.prev
```
On update: rotate entries, keep previous as fallback.

---

## GRUB 2 (Legacy BIOS/SeaBIOS) - RW_LEGACY

### Why GRUB?
- **Only option** for SeaBIOS/legacy boot
- **Mature** - Handles all x86 BIOS quirks
- **Chainloading** - Can boot other OSes
- **Module support** - LUKS, RAID, ZFS, etc.

### Installation
```bash
# Detect legacy BIOS (no /sys/firmware/efi)
if [ ! -d /sys/firmware/efi ]; then
    grub-install --target=i386-pc --boot-directory=/boot /dev/mmcblk0
fi
```

### Config (`/boot/grub/grub.cfg`)
```bash
set timeout=3
set default=0

# Disable graphical terminal - faster, less memory
terminal_output console
terminal_input console

# Module preload
insmod part_gpt
insmod part_msdos
insmod f2fs
insmod ext2
insmod gzio
insmod linux
insmod echo

menuentry "Chromebook Server OS (Server Profile)" {
    echo "Loading CBOS Server..."
    linux /vmlinuz-cbos-server root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet cgroup_enable=memory swapaccount=1
    initrd /initramfs-cbos-server
}

menuentry "Chromebook Server OS (Server Profile - Recovery)" {
    echo "Loading CBOS Server (Recovery)..."
    linux /vmlinuz-cbos-server root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet single
    initrd /initramfs-cbos-server-fallback
}

menuentry "Chromebook Server OS (Ultra-Lite Profile)" {
    echo "Loading CBOS Ultra-Lite..."
    linux /vmlinuz-cbos-ultra-lite root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet mitigations=off
    initrd /initramfs-cbos-ultra-lite
}

# Fallback to previous kernel
submenu "Previous Versions" {
    menuentry "CBOS Server (Previous Kernel)" {
        linux /vmlinuz-cbos-server.prev root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet
        initrd /initramfs-cbos-server.prev
    }
}
```

### GRUB Size Optimization
```bash
# Minimal GRUB build (Alpine: grub-bios)
# Disable: graphical, themes, fonts, nls, regex, script
# Enable only: part_gpt, part_msdos, f2fs, ext2, linux, gzio, echo
```

---

## extlinux (ARM64 U-Boot) - Experimental

### For MediaTek/Qualcomm ARM64 devices using U-Boot

### Config (`/boot/extlinux/extlinux.conf`)
```ini
TIMEOUT 30
DEFAULT cbos-server

MENU TITLE CBOS Boot Menu

LABEL cbos-server
    LINUX /vmlinuz-cbos-server
    INITRD /initramfs-cbos-server
    APPEND root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet cgroup_enable=memory swapaccount=1

LABEL cbos-server-recovery
    LINUX /vmlinuz-cbos-server
    INITRD /initramfs-cbos-server-fallback
    APPEND root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet single

LABEL cbos-ultra-lite
    LINUX /vmlinuz-cbos-ultra-lite
    INITRD /initramfs-cbos-ultra-lite
    APPEND root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet mitigations=off
```

### U-Boot Boot Script (`/boot/boot.scr`)
```bash
# Compiled with mkimage -A arm64 -T script -C none -n "CBOS Boot" -d boot.cmd boot.scr
# boot.cmd:
setenv bootargs "root=/dev/mmcblk0p3 rootfstype=f2fs ro quiet cgroup_enable=memory swapaccount=1"
load mmc 0:2 ${kernel_addr_r} /vmlinuz-cbos-server
load mmc 0:2 ${ramdisk_addr_r} /initramfs-cbos-server
load mmc 0:2 ${fdt_addr_r} /dtb/${fdtfile}
booti ${kernel_addr_r} ${ramdisk_addr_r} ${fdt_addr_r}
```

---

## USB Installer Bootloader (Dual)

The CBOS installation USB contains **both** systemd-boot and GRUB:

```
USB Drive (GPT)
├── EFI/
│   └── BOOT/
│       ├── BOOTX64.EFI          # systemd-boot (UEFI)
│       ├── BOOTAA64.EFI         # systemd-boot ARM64 (UEFI)
│       └── grubx64.efi          # GRUB (UEFI fallback)
├── boot/
│   ├── grub/
│   │   ├── grub.cfg             # GRUB config (BIOS)
│   │   ├── i386-pc/             # GRUB BIOS modules
│   │   └── x86_64-efi/          # GRUB UEFI modules
│   ├── syslinux/                # SYSLINUX for very old BIOS
│   ├── vmlinuz-cbos-installer
│   ├── initramfs-cbos-installer
│   └── dtb/                     # ARM64 device trees
└── cbos/
    ├── rootfs-ultra-lite.tar.zst
    ├── rootfs-server.tar.zst
    └── packages/
```

### Boot Priority
1. **UEFI systems** → `EFI/BOOT/BOOTX64.EFI` (systemd-boot)
2. **Legacy BIOS** → MBR bootstrap → `boot/grub/i386-pc/core.img` → GRUB
3. **Very old BIOS** → SYSLINUX (ISOLINUX for CD)

---

## Firmware Detection Logic

```bash
detect_bootloader() {
    local arch=$(uname -m)
    local firmware=""
    local bootloader=""
    
    # Check firmware type
    if [ -d /sys/firmware/efi ]; then
        # UEFI mode
        if grep -qi "mrchromebox" /sys/firmware/acpi/tables/DSDT 2>/dev/null; then
            firmware="mrchromebox-uefi"
        elif grep -qi "google" /sys/firmware/acpi/tables/DSDT 2>/dev/null; then
            firmware="stock-chromeos"
        else
            firmware="uefi-generic"
        fi
        
        if [ "$arch" = "x86_64" ]; then
            bootloader="systemd-boot"
        elif [ "$arch" = "aarch64" ]; then
            bootloader="systemd-boot"
        fi
    else
        # Legacy BIOS mode
        if dmidecode -s bios-vendor 2>/dev/null | grep -qi "sea bios\|mrchromebox"; then
            firmware="mrchromebox-rw_legacy"
        elif dmidecode -s bios-vendor 2>/dev/null | grep -qi "coreboot"; then
            firmware="coreboot-seabios"
        else
            firmware="legacy-generic"
        fi
        bootloader="grub-bios"
    fi
    
    # ARM64 U-Boot detection
    if [ "$arch" = "aarch64" ] && [ ! -d /sys/firmware/efi ]; then
        if grep -q "U-Boot" /proc/device-tree/model 2>/dev/null; then
            firmware="u-boot"
            bootloader="extlinux"
        fi
    fi
    
    echo "$firmware $bootloader"
}
```

---

## Installation Procedures

### UEFI (systemd-boot)
```bash
install_uefi_bootloader() {
    local esp_partition="${1}"   # e.g., /dev/mmcblk0p1
    local boot_partition="${2}"  # e.g., /dev/mmcblk0p2
    local root_partition="${3}"  # e.g., /dev/mmcblk0p3
    local profile="${4}"         # ultra-lite or server
    
    # Mount ESP
    mount "$esp_partition" /mnt/esp
    
    # Install systemd-boot
    bootctl --path=/mnt/esp install
    
    # Copy kernel/initramfs to boot partition
    mount "$boot_partition" /mnt/boot
    cp /build/kernel/vmlinuz-cbos-$profile /mnt/boot/
    cp /build/kernel/initramfs-cbos-$profile /mnt/boot/
    
    # Create loader entries
    cat > /mnt/esp/loader/entries/cbos-$profile.conf <<EOF
title   Chromebook Server OS ($profile Profile)
linux   /vmlinuz-cbos-$profile
initrd  /initramfs-cbos-$profile
options root=$root_partition rootfstype=f2fs ro quiet $(profile_kernel_args $profile)
EOF
    
    # Loader config
    cat > /mnt/esp/loader/loader.conf <<EOF
default  cbos-$profile
timeout  3
console-mode keep
editor   no
EOF
    
    umount /mnt/boot /mnt/esp
}
```

### Legacy BIOS (GRUB)
```bash
install_bios_bootloader() {
    local disk="${1}"            # e.g., /dev/mmcblk0
    local boot_partition="${2}"  # e.g., /dev/mmcblk0p2
    local root_partition="${3}"  # e.g., /dev/mmcblk0p3
    local profile="${4}"
    
    # Mount boot partition
    mount "$boot_partition" /mnt/boot
    
    # Install GRUB to disk MBR
    grub-install --target=i386-pc \
        --boot-directory=/mnt/boot \
        --modules="part_gpt part_msdos f2fs ext2 linux gzio echo" \
        "$disk"
    
    # Copy kernel/initramfs
    cp /build/kernel/vmlinuz-cbos-$profile /mnt/boot/
    cp /build/kernel/initramfs-cbos-$profile /mnt/boot/
    
    # Generate grub.cfg
    cat > /mnt/boot/grub/grub.cfg <<EOF
set timeout=3
set default=0
terminal_output console
terminal_input console

insmod part_gpt
insmod part_msdos
insmod f2fs
insmod ext2
insmod gzio
insmod linux
insmod echo

menuentry "Chromebook Server OS ($profile Profile)" {
    echo "Loading CBOS $profile..."
    linux /vmlinuz-cbos-$profile root=$root_partition rootfstype=f2fs ro quiet $(profile_kernel_args $profile)
    initrd /initramfs-cbos-$profile
}
EOF
    
    umount /mnt/boot
}
```

---

## Recovery & Fallback

### Bootloader Recovery USB
- Separate minimal USB with just bootloader installers
- Can repair systemd-boot or GRUB without full reinstall
- Menu: "Repair systemd-boot", "Repair GRUB", "Boot existing OS"

### Firmware Recovery
```bash
# If MrChromebox firmware corrupted:
# 1. Boot ChromeOS recovery USB
# 2. Flash MrChromebox firmware again
# 3. Reinstall CBOS bootloader

# If stock firmware (no MrChromebox):
# - Use Developer Mode + USB boot only
# - Cannot install to internal eMMC without firmware flash
```

---

## Secure Boot (Optional)

### For UEFI devices with Secure Boot enabled
```bash
# 1. Enroll Machine Owner Key (MOK)
mokutil --import /etc/cbos/keys/cbos-signing-key.der

# 2. Sign kernel
sbsign --key /etc/cbos/keys/db.key \
       --cert /etc/cbos/keys/db.crt \
       --output /boot/vmlinuz-cbos-server.signed \
       /boot/vmlinuz-cbos-server

# 3. Update bootloader entry to use signed kernel
```

### Keys Management
```
/etc/cbos/keys/
├── PK.crt/key          # Platform Key (owner)
├── KEK.crt/key         # Key Exchange Key
├── db.crt/key          # Allowed signatures (CBOS key)
├── dbx.crt             # Revoked signatures
└── cbos-signing-key.der # For MOK enrollment
```

---

## Testing Checklist

- [ ] UEFI boot: systemd-boot loads, shows menu, boots kernel
- [ ] Legacy BIOS: GRUB loads, shows menu, boots kernel
- [ ] ARM64 UEFI: systemd-boot works
- [ ] ARM64 U-Boot: extlinux works (if device available)
- [ ] A/B kernel fallback works (rename vmlinuz → vmlinuz.prev)
- [ ] Bootloader survives kernel update
- [ ] Bootloader survives OS update (rootfs replacement)
- [ ] Secure Boot: signed kernel boots with SB enabled
- [ ] USB installer boots on all target device classes
- [ ] Boot time < 3 seconds (kernel + initramfs load)