#!/bin/busybox sh
# Only inspect candidate optical/USB/virtual devices, always read-only.
export PATH=/bin
mount -t devtmpfs devtmpfs /dev || exec /bin/sh
exec </dev/console >/dev/console 2>&1
set -eu

halt_live() {
    echo "CBOS LIVE: $*"
    echo "The internal disks have not been mounted. Unplug the USB after shutdown."
    exec /bin/sh -i
}

mount -t proc proc /proc || halt_live "cannot mount proc"
mount -t sysfs sysfs /sys || halt_live "cannot mount sysfs"
mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs /run || halt_live "cannot mount RAM storage"
mkdir -p /run/media /run/lower /run/write /run/work /newroot

echo "CBOS LIVE: looking for the USB or optical image"
found=false
for attempt in $(seq 1 25); do
    for device in /dev/sr[0-9]* /dev/sd[a-z]* /dev/vd[a-z]*; do
        [ -b "$device" ] || continue
        # A native Chromebook eMMC/NVMe is not probed. An internal SATA disk
        # may appear as sdX, so accept only USB-backed sd devices.
        case "$device" in
            /dev/sd*)
                case "$(readlink -f "/sys/class/block/${device##*/}")" in
                    */usb[0-9]*/*) ;;
                    *) continue ;;
                esac
                ;;
        esac
        if mount -t iso9660 -o ro,nosuid,nodev,noexec "$device" /run/media 2>/dev/null; then
            if [ -f /run/media/CBOS-LIVE ] && [ -f /run/media/cbos-live.squashfs ]; then
                found=true
                break 2
            fi
            umount /run/media || halt_live "cannot release unmatched media"
        fi
    done
    sleep 1
done
[ "$found" = true ] || halt_live "CBOS USB not found"

mount -t squashfs -o loop,ro,nosuid,nodev /run/media/cbos-live.squashfs /run/lower ||
    halt_live "cannot open live filesystem"
mount -t overlay -o lowerdir=/run/lower,upperdir=/run/write,workdir=/run/work overlay /newroot ||
    halt_live "cannot create RAM-only overlay"
[ -x /newroot/sbin/init ] || halt_live "live image is missing its init"
mkdir -p /newroot/run /newroot/dev /newroot/proc /newroot/sys

# Replace only the RAM copy of inittab. No unattended service, mount, login
# or install path runs. The physical console is the only entry point.
cat >/newroot/etc/inittab <<'INITTAB'
::sysinit:/bin/sh -c "echo CBOS_LIVE_READY; if [ -c /dev/ttyS0 ]; then /bin/busybox timeout 2 /bin/sh -c 'echo CBOS_LIVE_READY > /dev/ttyS0' || true; fi"
::sysinit:/bin/echo Read-only USB test mode. Changes are stored in RAM.
::respawn:/bin/sh -l
::ctrlaltdel:/sbin/reboot
INITTAB
for dir in run dev proc sys; do
    mount -o move "/$dir" "/newroot/$dir" || halt_live "cannot move $dir"
done
exec switch_root -c /dev/console /newroot /sbin/init
