#!/bin/sh
# qemu-run.sh - boot Miniposix ISO in QEMU (x86_64)
set -eu

ISO=${1:-build/miniposix-base-x86_64.iso}
: "${QEMU:=qemu-system-x86_64}"
: "${MEM:=512M}"
: "${CPUS:=2}"

if [ ! -f "${ISO}" ]; then
    echo "ISO not found: ${ISO}" >&2
    exit 1
fi

BIOS_ARGS=""
if [ -n "${OVMF_CODE:-}" ] && [ -f "${OVMF_CODE}" ]; then
    BIOS_ARGS="-drive if=pflash,format=raw,readonly=on,file=${OVMF_CODE}"
fi

# shellcheck disable=SC2086
exec "${QEMU}" \
    -m "${MEM}" \
    -smp "${CPUS}" \
    -cdrom "${ISO}" \
    -boot d \
    -nographic \
    -serial mon:stdio \
    -no-reboot \
    -device virtio-net-pci,netdev=net0 \
    -netdev user,id=net0 \
    ${BIOS_ARGS}
