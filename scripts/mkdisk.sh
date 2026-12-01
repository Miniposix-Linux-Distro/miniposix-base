#!/usr/bin/env bash
# Builds build/disk.img: GPT, p1 = FAT32 ESP (512 MiB), p2 = btrfs root.
# Both filesystems are created as plain images and then copied into the disk,
# so no loop device or root privileges are needed.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
DISK="$B/disk.img"
ESP="$B/esp.img"
ROOT="$B/root.img"

DISK_SIZE="${DISK_SIZE:-4G}"
ESP_START=1
ESP_END=513
ROOT_LABEL="LIPOS_ROOT"

mkdir -p "$B"
rm -f "$DISK" "$ESP" "$ROOT"

echo "==> partitioning $DISK_SIZE"
truncate -s "$DISK_SIZE" "$DISK"
parted -s "$DISK" \
  mklabel gpt \
  mkpart ESP fat32 1MiB 513MiB set 1 esp on \
  mkpart "$ROOT_LABEL" btrfs 513MiB 100%
parted -s "$DISK" name 2 "$ROOT_LABEL"
parted -s "$DISK" print | sed 's/^/    /'

echo "==> ESP (FAT32, 512 MiB)"
mkfs.vfat -C -F32 -n LIPOS_ESP "$ESP" 524288 >/dev/null
mmd -i "$ESP" ::/EFI ::/EFI/BOOT
mcopy -i "$ESP" "$B/esp/EFI/BOOT/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
mcopy -i "$ESP" "$B/vmlinuz" ::/vmlinuz

echo "==> root (btrfs, populated from build/rootfs)"
truncate -s 3500M "$ROOT"
mkfs.btrfs -f -L lipos -r "$REPO/build/rootfs" "$ROOT" >/dev/null

echo "==> copying filesystems into the disk"
dd if="$ESP" of="$DISK" bs=1M seek=$ESP_START conv=notrunc status=none
dd if="$ROOT" of="$DISK" bs=1M seek=$ESP_END conv=notrunc status=none

echo "==> done: $DISK ($(du -h "$DISK" | cut -f1) on disk, $(du -h --apparent-size "$DISK" | cut -f1) apparent)"
