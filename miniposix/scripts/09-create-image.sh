#!/bin/sh
# 09-create-image.sh - package initramfs and create hybrid BIOS+UEFI ISO
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

: "${LIMINE_VERSION:=8.7.0}"
: "${LIMINE_URL:=https://github.com/limine-bootloader/limine/releases/download/v${LIMINE_VERSION}/limine-${LIMINE_VERSION}.tar.gz}"
# SHA256 must be set for reproducibility; update when bumping version.
: "${LIMINE_SHA256:=a70a11f69b4ca5d85d11efca6f273eb26bfda0d22ab49f4bd0a15d7fafe0d047}"

require_cmd xorriso cpio gzip find tar make

ensure_dir "${ISO_DIR}/boot" "${ISO_DIR}/boot/limine" "${ISO_DIR}/EFI/BOOT"

VMLINUX="${BOOT_DIR}/vmlinuz"
[ -f "${VMLINUX}" ] || die "Kernel not found: ${VMLINUX}. Run 02-build-kernel.sh"

log "Creating initramfs"
INITRAMFS="${ISO_DIR}/boot/initramfs.cpio.gz"
(
    cd "${ROOTFS}"
    # Use find | cpio for reproducible-ish root-owned archive
    find . -print0 | LC_ALL=C sort -z | cpio --null -o -H newc --owner=0:0
) | gzip -9 > "${INITRAMFS}"
[ -f "${INITRAMFS}" ] || die "initramfs not created"

log "Copying kernel to ISO tree"
cp "${VMLINUX}" "${ISO_DIR}/boot/vmlinuz"

log "Preparing Limine ${LIMINE_VERSION}"
LIMINE_TAR="${SRC_DIR}/limine-${LIMINE_VERSION}.tar.gz"
LIMINE_SRC="${SRC_DIR}/limine-${LIMINE_VERSION}"
if [ "${LIMINE_SHA256}" = "REPLACE_WITH_LIMINE_SHA256" ]; then
    warn "LIMINE_SHA256 is placeholder; download will be unverified - set LIMINE_SHA256"
    fetch "${LIMINE_URL}" "${LIMINE_TAR}"
else
    fetch_verify "${LIMINE_URL}" "${LIMINE_TAR}" "${LIMINE_SHA256}"
fi
[ -d "${LIMINE_SRC}" ] || extract_tar "${LIMINE_TAR}" "${SRC_DIR}"

# Build Limine if needed. Release tarballs ship configure and vendored deps,
# but no generated GNUmakefile, and all products land in bin/.
LIMINE_BIN="${LIMINE_SRC}/bin"
if [ ! -x "${LIMINE_BIN}/limine" ]; then
    require_cmd clang ld.lld llvm-ar llvm-objcopy nasm mcopy
    if [ ! -f "${LIMINE_SRC}/GNUmakefile" ]; then
        log "Configuring Limine ${LIMINE_VERSION}"
        if ! (
            cd "${LIMINE_SRC}"
            ./configure \
                --enable-bios --enable-bios-cd \
                --enable-uefi-x86-64 --enable-uefi-cd \
                CC="${HOSTCC:-cc}" \
                >"${LOG_DIR}/limine-configure.log" 2>&1
        ); then
            tail -n 40 "${LOG_DIR}/limine-configure.log" >&2 || true
            die "Limine configure failed; see ${LOG_DIR}/limine-configure.log"
        fi
    fi
    log "Building Limine ${LIMINE_VERSION}"
    run_log limine-make env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
        make -C "${LIMINE_SRC}" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
fi

for _f in limine limine-bios.sys limine-bios-cd.bin limine-uefi-cd.bin BOOTX64.EFI; do
    [ -f "${LIMINE_BIN}/${_f}" ] || die "Missing Limine file: ${LIMINE_BIN}/${_f}"
done
for _f in limine-bios.sys limine-bios-cd.bin limine-uefi-cd.bin; do
    cp "${LIMINE_BIN}/${_f}" "${ISO_DIR}/boot/limine/"
done
cp "${LIMINE_BIN}/BOOTX64.EFI" "${ISO_DIR}/EFI/BOOT/BOOTX64.EFI"

# Limine config
cp "${ROOT}/boot/limine.conf" "${ISO_DIR}/boot/limine/limine.conf"

ISO_OUT="${BUILD_DIR}/miniposix-x86_64.iso"
log "Creating hybrid ISO: ${ISO_OUT}"
run_log xorriso xorriso -as mkisofs \
    -R -r -J \
    -b boot/limine/limine-bios-cd.bin \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    -hfsplus \
    -apm-block-size 2048 \
    --efi-boot boot/limine/limine-uefi-cd.bin \
    -efi-boot-part --efi-boot-image --protective-msdos-label \
    "${ISO_DIR}" -o "${ISO_OUT}"

# Install BIOS stage into ISO
run_log limine-bios-install "${LIMINE_BIN}/limine" bios-install "${ISO_OUT}"

[ -f "${ISO_OUT}" ] || die "ISO not created"
log "ISO created: ${ISO_OUT}"
