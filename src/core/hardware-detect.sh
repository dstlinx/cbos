#!/bin/bash
# CBOS Hardware Detection
# Runs at boot and during installation to identify hardware capabilities

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

log() { echo "[$(date '+%H:%M:%S')] $*"; }

# Output format: JSON for programmatic use
output_json() {
    cat <<EOF
{
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "cpu": $(detect_cpu),
  "memory": $(detect_memory),
  "storage": $(detect_storage),
  "firmware": $(detect_firmware),
  "network": $(detect_network),
  "gpu": $(detect_gpu),
  "battery": $(detect_battery),
  "chromeos_ec": $(detect_chromeos_ec),
  "compatibility": $(assess_compatibility)
}
EOF
}

detect_cpu() {
    local vendor model cores threads arch flags vmx avx2 amx

    vendor=$(grep -m1 'vendor_id' /proc/cpuinfo | cut -d: -f2 | xargs)
    model=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs)
    cores=$(grep -c '^processor' /proc/cpuinfo)
    threads=$(lscpu -p | grep -v '^#' | wc -l)
    arch=$(uname -m)

    # CPU flags
    flags=$(grep -m1 'flags' /proc/cpuinfo | cut -d: -f2 | xargs)
    vmx=$(echo "$flags" | grep -q '\bvmx\b' && echo true || echo false)
    svm=$(echo "$flags" | grep -q '\bsvm\b' && echo true || echo false)
    avx2=$(echo "$flags" | grep -q '\bavx2\b' && echo true || echo false)
    avx512=$(echo "$flags" | grep -q '\bavx512f\b' && echo true || echo false)
    amx=$(echo "$flags" | grep -q '\bamx\b' && echo true || echo false)
    neon=$(echo "$flags" | grep -q '\bneon\b' && echo true || echo false)
    sve=$(echo "$flags" | grep -q '\bsve\b' && echo true || echo false)

    # Microarchitecture
    microarch=$(lscpu | grep 'Model name' | cut -d: -f2 | xargs || echo "unknown")

    cat <<EOF
{
    "vendor": "$vendor",
    "model": "$model",
    "microarchitecture": "$microarch",
    "cores": $cores,
    "threads": $threads,
    "architecture": "$arch",
    "virtualization": {"vmx": $vmx, "svm": $svm},
    "extensions": {"avx2": $avx2, "avx512": $avx512, "amx": $amx, "neon": $neon, "sve": $sve},
    "flags": "$flags"
}
EOF
}

detect_memory() {
    local total_kb available_kb total_gb
    total_kb=$(grep 'MemTotal' /proc/meminfo | awk '{print $2}')
    available_kb=$(grep 'MemAvailable' /proc/meminfo | awk '{print $2}')
    total_gb=$(echo "scale=1; $total_kb / 1024 / 1024" | bc)

    # Memory slots (from dmidecode if available)
    local slots=""
    if command -v dmidecode >/dev/null 2>&1; then
        slots=$(dmidecode -t memory 2>/dev/null | grep -c '^[:space:]*Locator:' || echo "unknown")
    fi

    cat <<EOF
{
    "total_kb": $total_kb,
    "available_kb": $available_kb,
    "total_gb": $total_gb,
    "slots": "$slots"
}
EOF
}

detect_storage() {
    local devices=()

    for dev in /sys/block/*/; do
        dev=${dev%/}
        dev=${dev##*/}
        [[ "$dev" =~ ^(loop|ram|zram|dm-) ]] && continue

        local size type model vendor rotational
        size=$(cat "$dev/size" 2>/dev/null || echo 0)
        size_gb=$(echo "scale=2; $size * 512 / 1024 / 1024 / 1024" | bc)

        if [ -f "$dev/device/model" ]; then
            model=$(cat "$dev/device/model" 2>/dev/null | xargs)
        else
            model="unknown"
        fi

        if [ -f "$dev/device/vendor" ]; then
            vendor=$(cat "$dev/device/vendor" 2>/dev/null | xargs)
        else
            vendor="unknown"
        fi

        rotational=$(cat "$dev/queue/rotational" 2>/dev/null || echo 0)
        type="ssd"
        [ "$rotational" = "1" ] && type="hdd"

        # Detect eMMC vs NVMe vs SATA
        case "$dev" in
            mmcblk*) type="emmc" ;;
            nvme*) type="nvme" ;;
            sd*) type="sd" ;;
        esac

        devices+=("$(cat <<DEV
{
    "device": "/dev/$dev",
    "name": "$dev",
    "size_gb": $size_gb,
    "type": "$type",
    "model": "$model",
    "vendor": "$vendor"
}
DEV
)")
    done

    # Join devices with commas
    local devices_json=$(IFS=,; echo "${devices[*]}")

    cat <<EOF
{
    "devices": [$devices_json]
}
EOF
}

detect_firmware() {
    local firmware_type="unknown"
    local vendor=""
    local version=""
    local mrchromebox=false
    local uefi=false
    local legacy=false

    # UEFI check
    if [ -d /sys/firmware/efi ]; then
        uefi=true
        firmware_type="uefi"
        vendor=$(cat /sys/firmware/efi/fw_vendor 2>/dev/null | xargs || echo "unknown")
        version=$(cat /sys/firmware/efi/fw_version 2>/dev/null | xargs || echo "unknown")

        # Check for MrChromebox
        if echo "$vendor" | grep -qi "mrchromebox"; then
            mrchromebox=true
            firmware_type="mrchromebox-uefi"
        elif echo "$vendor" | grep -qi "google\|chromeos"; then
            firmware_type="stock-chromeos"
        fi
    else
        legacy=true
        firmware_type="legacy-bios"

        # Check for SeaBIOS / MrChromebox RW_LEGACY
        if command -v dmidecode >/dev/null 2>&1; then
            vendor=$(dmidecode -s bios-vendor 2>/dev/null | xargs || echo "unknown")
            version=$(dmidecode -s bios-version 2>/dev/null | xargs || echo "unknown")

            if echo "$vendor" | grep -qi "sea bios\|mrchromebox"; then
                mrchromebox=true
                firmware_type="mrchromebox-rw_legacy"
            elif echo "$vendor" | grep -qi "coreboot"; then
                firmware_type="coreboot-seabios"
            fi
        fi
    fi

    # ARM U-Boot detection
    if [ -f /proc/device-tree/model ]; then
        local model=$(cat /proc/device-tree/model 2>/dev/null | xargs)
        if echo "$model" | grep -qi "u-boot"; then
            firmware_type="u-boot"
            uefi=false
            legacy=false
        fi
    fi

    cat <<EOF
{
    "type": "$firmware_type",
    "vendor": "$vendor",
    "version": "$version",
    "mrchromebox": $mrchromebox,
    "uefi": $uefi,
    "legacy_bios": $legacy
}
EOF
}

detect_network() {
    local interfaces=()

    for iface in /sys/class/net/*/; do
        iface=${iface%/}
        iface=${iface##*/}
        [[ "$iface" = "lo" ]] && continue

        local type driver mac speed mtu
        type=$(cat "$iface/type" 2>/dev/null || echo "unknown")
        driver=$(readlink -f "$iface/device/driver" 2>/dev/null | xargs basename || echo "unknown")
        mac=$(cat "$iface/address" 2>/dev/null || echo "unknown")
        speed=$(cat "$iface/speed" 2>/dev/null || echo "unknown")
        mtu=$(cat "$iface/mtu" 2>/dev/null || echo "unknown")

        # Wireless info
        local wireless=false ssid=""
        if [ -d "$iface/wireless" ] || command -v iw >/dev/null 2>&1 && iw "$iface" info >/dev/null 2>&1; then
            wireless=true
            ssid=$(iw "$iface" link 2>/dev/null | grep SSID | cut -d: -f2 | xargs || echo "")
        fi

        interfaces+=("$(cat <<IFACE
{
    "name": "$iface",
    "type": "$type",
    "driver": "$driver",
    "mac": "$mac",
    "speed_mbps": "$speed",
    "mtu": $mtu,
    "wireless": $wireless,
    "ssid": "$ssid"
}
IFACE
)")
    done

    local interfaces_json=$(IFS=,; echo "${interfaces[*]}")

    cat <<EOF
{
    "interfaces": [$interfaces_json]
}
EOF
}

detect_gpu() {
    local gpus=()

    # Check for Intel/AMD/Nvidia/Qualcomm GPUs
    for dev in /sys/class/drm/card*/; do
        [ -d "$dev" ] || continue
        local name vendor
        name=$(cat "$dev/device/uevent" 2>/dev/null | grep DRIVER= | cut -d= -f2)
        vendor=$(cat "$dev/device/uevent" 2>/dev/null | grep PCI_ID= | cut -d= -f2)
        gpus+=("{\"name\": \"$name\", \"vendor\": \"$vendor\"}")
    done

    # Also check lspci
    if command -v lspci >/dev/null 2>&1; then
        lspci -nn | grep -i vga | while read -r line; do
            gpus+=("{\"info\": \"$line\"}")
        done
    fi

    local gpus_json=$(IFS=,; echo "${gpus[*]}")

    cat <<EOF
{
    "devices": [$gpus_json]
}
EOF
}

detect_battery() {
    local has_battery=false
    local capacity=0 status="unknown" technology="unknown"

    if [ -d /sys/class/power_supply/BAT0 ] || [ -d /sys/class/power_supply/BAT1 ]; then
        has_battery=true
        local bat_dir=$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -1)
        capacity=$(cat "$bat_dir/capacity" 2>/dev/null || echo 0)
        status=$(cat "$bat_dir/status" 2>/dev/null || echo "unknown")
        technology=$(cat "$bat_dir/technology" 2>/dev/null || echo "unknown")
    fi

    cat <<EOF
{
    "present": $has_battery,
    "capacity_percent": $capacity,
    "status": "$status",
    "technology": "$technology"
}
EOF
}

detect_chromeos_ec() {
    local present=false
    local version="" features=()

    if [ -d /sys/class/chromeos/cros_ec ] || [ -c /dev/cros_ec ]; then
        present=true
        version=$(cat /sys/class/chromeos/cros_ec/version 2>/dev/null | xargs || echo "unknown")

        # Check features
        [ -f /sys/class/chromeos/cros_ec/lightbar ] && features+=("lightbar")
        [ -f /sys/class/chromeos/cros_ec/accel ] && features+=("accelerometer")
        [ -f /sys/class/chromeos/cros_ec/als ] && features+=("ambient_light")
        [ -f /sys/class/chromeos/cros_ec/fan ] && features+=("fan_control")
    fi

    local features_json=$(IFS=,; echo "${features[*]}")

    cat <<EOF
{
    "present": $present,
    "version": "$version",
    "features": [$features_json]
}
EOF
}

assess_compatibility() {
    local cpu_ok=true ram_ok=true storage_ok=true firmware_ok=true
    local issues=() warnings=() profile_recommendation="server"

    # CPU check
    local vmx=$(grep -m1 'flags' /proc/cpuinfo | grep -q '\bvmx\b' && echo true || echo false)
    local svm=$(grep -m1 'flags' /proc/cpuinfo | grep -q '\bsvm\b' && echo true || echo false)
    if [ "$vmx" = "false" ] && [ "$svm" = "false" ]; then
        warnings+=("No hardware virtualization (VMX/SVM) - containers will be slower")
    fi

    # RAM check
    local total_kb=$(grep 'MemTotal' /proc/meminfo | awk '{print $2}')
    local total_gb=$(echo "scale=1; $total_kb / 1024 / 1024" | bc)
    if (( $(echo "$total_gb < 2" | bc -l) )); then
        cpu_ok=false
        issues+=("RAM < 2GB - cannot run CBOS")
    elif (( $(echo "$total_gb < 4" | bc -l) )); then
        warnings+=("RAM < 4GB - ultra-lite profile recommended")
        profile_recommendation="ultra-lite"
    fi

    # Storage check
    local root_disk_gb=0
    for dev in /sys/block/mmcblk* /sys/block/nvme* /sys/block/sd*; do
        [ -b "/dev/${dev##*/}" ] || continue
        local size=$(cat "$dev/size" 2>/dev/null || echo 0)
        local size_gb=$(echo "scale=2; $size * 512 / 1024 / 1024 / 1024" | bc)
        if (( $(echo "$size_gb > $root_disk_gb" | bc -l) )); then
            root_disk_gb=$size_gb
        fi
    done
    if (( $(echo "$root_disk_gb < 8" | bc -l) )); then
        storage_ok=false
        issues+=("Storage < 8GB - insufficient for installation")
    elif (( $(echo "$root_disk_gb < 16" | bc -l) )); then
        warnings+=("Storage < 16GB - limited space for containers/data")
    fi

    # Firmware check
    if [ -d /sys/firmware/efi ]; then
        firmware_ok=true
    elif command -v dmidecode >/dev/null 2>&1; then
        local vendor=$(dmidecode -s bios-vendor 2>/dev/null | xargs || echo "")
        if echo "$vendor" | grep -qi "sea bios\|mrchromebox\|coreboot"; then
            firmware_ok=true
        else
            firmware_ok=false
            issues+=("No supported firmware (need MrChromebox UEFI or RW_LEGACY)")
        fi
    else
        firmware_ok=false
        issues+=("Cannot detect firmware type")
    fi

    # Overall compatibility
    local compatible=true
    [ "$cpu_ok" = "false" ] && compatible=false
    [ "$ram_ok" = "false" ] && compatible=false
    [ "$storage_ok" = "false" ] && compatible=false
    [ "$firmware_ok" = "false" ] && compatible=false

    local issues_json=$(IFS=,; echo "${issues[*]}")
    local warnings_json=$(IFS=,; echo "${warnings[*]}")

    cat <<EOF
{
    "compatible": $compatible,
    "profile_recommendation": "$profile_recommendation",
    "cpu_ok": $cpu_ok,
    "ram_ok": $ram_ok,
    "storage_ok": $storage_ok,
    "firmware_ok": $firmware_ok,
    "issues": [$issues_json],
    "warnings": [$warnings_json]
}
EOF
}

# Main
case "${1:-json}" in
    json) output_json ;;
    cpu) detect_cpu ;;
    memory) detect_memory ;;
    storage) detect_storage ;;
    firmware) detect_firmware ;;
    network) detect_network ;;
    gpu) detect_gpu ;;
    battery) detect_battery ;;
    chromeos-ec) detect_chromeos_ec ;;
    compatibility) assess_compatibility ;;
    *) echo "Usage: $0 [json|cpu|memory|storage|firmware|network|gpu|battery|chromeos-ec|compatibility]" ;;
esac