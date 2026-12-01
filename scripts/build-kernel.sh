#!/usr/bin/env bash
# Builds the Linux kernel for the distro.  The kernel is the only component we do
# not write ourselves; everything needed is built in (=y) so the system boots
# without an initramfs straight into our PID1.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
VER="${KERNEL_VERSION:-7.3.7}"
SRC="$REPO/build/kernel-src"
KDIR="$SRC/linux-$VER"
TARBALL="$SRC/linux-$VER.tar.xz"

mkdir -p "$SRC"

valid_tarball() {
  [ -s "$TARBALL" ] && tar -tf "$TARBALL" >/dev/null 2>&1
}

if [ ! -d "$KDIR" ]; then
  if ! valid_tarball; then
    rm -f "$TARBALL" "$TARBALL.part"
    echo "==> downloading linux-$VER"
    curl -fL --retry 3 --retry-delay 2 -o "$TARBALL.part" \
      "https://cdn.kernel.org/pub/linux/kernel/v${VER%%.*}.x/linux-$VER.tar.xz"
    mv "$TARBALL.part" "$TARBALL"
    valid_tarball || { echo "!! tarball is corrupt"; exit 1; }
  fi
  echo "==> extracting"
  tar -C "$SRC" -xf "$TARBALL"
fi

cd "$KDIR"

if [ ! -f .config ]; then
  echo "==> defconfig"
  make defconfig >/dev/null
  ./scripts/config \
    --enable EFI --enable EFI_STUB --enable EFI_PARTITION \
    --enable BTRFS_FS --enable BTRFS_FS_POSIX_ACL \
    --enable VIRTIO --enable VIRTIO_PCI --enable VIRTIO_BLK --enable VIRTIO_PCI_LEGACY \
    --enable DEVTMPFS --enable DEVTMPFS_MOUNT \
    --enable FB --enable FB_EFI --enable FB_SIMPLE \
    --enable FRAMEBUFFER_CONSOLE --enable FRAMEBUFFER_CONSOLE_DETECT_PRIMARY \
    --enable VT --enable VT_CONSOLE \
    --enable SERIO_I8042 --enable KEYBOARD_ATKBD \
    --enable SERIAL_8250 --enable SERIAL_8250_CONSOLE \
    --enable UNIX98_PTYS --enable TMPFS --enable PROC_FS --enable SYSFS \
    --disable LOGO
  make olddefconfig >/dev/null
  echo "==> config ready (btrfs/virtio/efifb built in)"
fi

echo "==> building bzImage with $(nproc) jobs"
make -j"$(nproc)" bzImage

mkdir -p "$REPO/build"
cp -f arch/x86/boot/bzImage "$REPO/build/vmlinuz"
echo "==> build/vmlinuz: $(du -h "$REPO/build/vmlinuz" | cut -f1)"
