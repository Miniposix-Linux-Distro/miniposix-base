#!/usr/bin/env bash
# Full build: loader (UEFI), PID1 + userland (musl, static), rootfs, disk image.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
B="$REPO/build"
ROOTFS="$B/rootfs"
MUSL=x86_64-unknown-linux-musl
UEFI=x86_64-unknown-uefi

echo "==> loader ($UEFI)"
cargo build --release --target "$UEFI" -p boot

echo "==> init + userland ($MUSL, static)"
cargo build --release --target "$MUSL" -p init -p user

echo "==> staging rootfs"
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"/{bin,sbin,usr/bin,etc/services.d,dev,proc,sys,run,tmp,root,home,mnt,var}
mkdir -p "$ROOTFS"/{usr/lib/pkg,etc/pkg/repos.d,etc/pkg/ssh,var/lib/pkg,var/cache/pkg,boot}
install -m 0755 "target/$MUSL/release/init" "$ROOTFS/sbin/init"
install -m 0755 "target/$MUSL/release/user" "$ROOTFS/bin/user"
for applet in sh getty ls cat echo pwd uname hostname mkdir rmdir rm cp mv ln touch \
              head tail wc grep sleep date id whoami ps kill true false test '[' \
              clear env mount chmod stat yes printf sed tr cut sort uniq tee \
              basename dirname expr find xargs comm od chown chgrp sync tty \
              nohup paste fold split mkfifo unlink df cksum cmp logname; do
  ln -sf user "$ROOTFS/bin/$applet"
done
cp -r rootfs/etc/. "$ROOTFS/etc/"
chmod 0755 "$ROOTFS/root" "$ROOTFS/tmp"
chmod 1777 "$ROOTFS/tmp"

echo "==> package manager"
install -m 0755 pkg/pkg.sh "$ROOTFS/usr/bin/pkg"
install -m 0755 pkg/pkg-base.sh "$ROOTFS/usr/bin/pkg-base"
install -m 0644 pkg/lib.sh "$ROOTFS/usr/lib/pkg/lib.sh"
if [ -f keys/lipos-pkg ]; then
  install -m 0600 keys/lipos-pkg "$ROOTFS/etc/pkg/ssh/id_ed25519"
  install -m 0644 keys/lipos-pkg.pub "$ROOTFS/etc/pkg/ssh/id_ed25519.pub"
fi

echo "==> kernel"
if [ ! -f "$B/vmlinuz" ]; then
  bash scripts/build-kernel.sh
fi

echo "==> ESP payload"
rm -rf "$B/esp"
mkdir -p "$B/esp/EFI/BOOT"
install -m 0644 "target/$UEFI/release/boot.efi" "$B/esp/EFI/BOOT/BOOTX64.EFI"
install -m 0644 "$B/vmlinuz" "$B/esp/vmlinuz"

echo "==> boot files for the package repo"
mkdir -p "$ROOTFS/boot/EFI/BOOT"
install -m 0644 "$B/esp/EFI/BOOT/BOOTX64.EFI" "$ROOTFS/boot/EFI/BOOT/BOOTX64.EFI"
install -m 0644 "$B/vmlinuz" "$ROOTFS/boot/vmlinuz"

echo "==> package repository (system install + recovery)"
bash scripts/mkpkgs.sh

echo "==> disk image"
bash scripts/mkdisk.sh

echo
echo "built:"
echo "  $B/disk.img"
echo "  loader : $(stat -c %s "$B/esp/EFI/BOOT/BOOTX64.EFI") bytes"
echo "  kernel : $(stat -c %s "$B/vmlinuz") bytes"
echo "  init   : $(stat -c %s "$ROOTFS/sbin/init") bytes (static musl)"
echo
echo "run: bash scripts/run-qemu.sh"
