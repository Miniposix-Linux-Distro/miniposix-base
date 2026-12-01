#!/usr/bin/env bash
# Boots build/disk.img in QEMU through OVMF.
#   bash scripts/run-qemu.sh            window + console
#   bash scripts/run-qemu.sh --headless no window, serial on stdio, QMP socket
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
DISK="$B/disk.img"

[ -f "$DISK" ] || { echo "no $DISK: run scripts/build.sh first"; exit 1; }

OVMF_CODE="${OVMF_CODE:-/usr/share/OVMF/x64/OVMF_CODE.4m.fd}"
OVMF_VARS="${OVMF_VARS:-/usr/share/OVMF/x64/OVMF_VARS.4m.fd}"
if [ ! -f "$OVMF_CODE" ]; then
  for cand in /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd; do
    [ -f "$cand" ] && OVMF_CODE="$cand" && break
  done
fi
[ -f "$OVMF_CODE" ] || { echo "OVMF not found (install edk2-ovmf)"; exit 1; }
[ -f "$OVMF_VARS" ] || { echo "OVMF_VARS not found: $OVMF_VARS"; exit 1; }

cp -f "$OVMF_VARS" "$B/vars.fd"

SHARE=(-device virtio-blk-pci,drive=d0)
BASE=(
  -machine q35,accel=kvm:tcg -m 2G -smp 2
  -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE"
  -drive if=pflash,format=raw,file="$B/vars.fd"
  -drive file="$DISK",format=raw,if=none,id=d0
  "${SHARE[@]}"
  -device VGA,vgamem_mb=32
)

case "${1:-}" in
  --headless)
    exec qemu-system-x86_64 "${BASE[@]}" \
      -display none \
      -serial mon:stdio \
      -qmp "unix:$B/qmp.sock,server,nowait"
    ;;
  *)
    exec qemu-system-x86_64 "${BASE[@]}" \
      -display gtk \
      -serial file:"$B/serial.log"
    ;;
esac
