#!/bin/bash
# Boot as a read-only virtual CD or USB, without any internal disk attached.
set -euo pipefail
iso=$(realpath -- "${1:?Usage: smoke-live-iso.sh ISO [bios|uefi-usb]}")
mode=${2:-bios}
log=$(mktemp)
pid=
vars=
cleanup() {
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -f -- "$log"
    if [[ -n "$vars" ]]; then rm -f -- "$vars"; fi
}
trap cleanup EXIT
case "$mode" in
    bios) boot=(-boot order=d -cdrom "$iso") ;;
    uefi-usb)
        firmware=${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}
        vars_template=${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}
        [[ -r "$firmware" && -r "$vars_template" ]] || {
            echo "OVMF CODE/VARS firmware pair is missing: $firmware / $vars_template" >&2
            exit 1
        }
        vars=$(mktemp)
        cp -- "$vars_template" "$vars"
        boot=(-drive "if=pflash,unit=0,format=raw,readonly=on,file=$firmware"
            -drive "if=pflash,unit=1,format=raw,file=$vars" -device qemu-xhci
            -drive "id=cbos,if=none,format=raw,file=$iso,readonly=on"
            -device usb-storage,drive=cbos,bootindex=1)
        ;;
    *) echo "Unknown boot mode: $mode" >&2; exit 1 ;;
esac
qemu-system-x86_64 -machine q35,accel=tcg -m 1536 -smp 2 -no-reboot -nic none \
    -display none -monitor none -serial "file:$log" "${boot[@]}" &
pid=$!
for ((n=0; n<180; n++)); do
    if grep -q 'CBOS_LIVE_READY' "$log"; then
        echo "$mode: CBOS reached live init with no internal disk"
        exit 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 1
done
cat "$log" >&2
echo "$mode: no CBOS_LIVE_READY marker" >&2
exit 1
