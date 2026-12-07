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

require_cmd xorriso cpio gzip find sort tar make sha256sum mksquashfs unsquashfs

# Rebuild the ISO tree from scratch so stale files from earlier runs cannot
# leak into the image.
clean_dir "${ISO_DIR}"
ensure_dir "${ISO_DIR}/boot" "${ISO_DIR}/boot/limine" "${ISO_DIR}/EFI/BOOT"

VMLINUX="${BOOT_DIR}/vmlinuz"
[ -f "${VMLINUX}" ] || die "Kernel not found: ${VMLINUX}. Run 02-build-kernel.sh"

log "Creating live SquashFS root"
SQUASHFS="${ISO_DIR}/boot/rootfs.squashfs"
rm -f "${SQUASHFS}"
run_log squashfs mksquashfs "${ROOTFS}" "${SQUASHFS}" \
    -noappend -all-root -comp zstd
[ -s "${SQUASHFS}" ] || die "SquashFS root filesystem not created"

# The full rootfs lives in rootfs.squashfs.  The initramfs only needs enough
# tools to find the ISO, mount the SquashFS through the loop driver, build a
# writable overlay and exec s6-linux-init.  Limine now reads a few hundred KiB
# instead of the whole rootfs before the kernel starts, so the boot logo is on
# screen within the first second.
log "Creating initramfs"
INITRAMFS="${ISO_DIR}/boot/initramfs.cpio.gz"
INITRAMFS_CPIO="${BUILD_DIR}/initramfs.cpio"
LIVE_INITRAMFS="${BUILD_DIR}/live-initramfs"
rm -f "${INITRAMFS_CPIO}" "${INITRAMFS}"
clean_dir "${LIVE_INITRAMFS}"
ensure_dir "${LIVE_INITRAMFS}/bin" "${LIVE_INITRAMFS}/sbin" \
    "${LIVE_INITRAMFS}/dev" "${LIVE_INITRAMFS}/proc" \
    "${LIVE_INITRAMFS}/sys" "${LIVE_INITRAMFS}/run" \
    "${LIVE_INITRAMFS}/tmp" "${LIVE_INITRAMFS}/iso" \
    "${LIVE_INITRAMFS}/squash" "${LIVE_INITRAMFS}/overlay" \
    "${LIVE_INITRAMFS}/newroot"

cp "${ROOTFS}/usr/bin/dash" "${LIVE_INITRAMFS}/bin/sh"
for _tool in mount umount switch_root chroot mkdir ln mkfifo mknod; do
    [ -x "${ROOTFS}/usr/bin/${_tool}" ] || \
        die "missing initramfs tool: /usr/bin/${_tool}"
    cp "${ROOTFS}/usr/bin/${_tool}" "${LIVE_INITRAMFS}/bin/${_tool}"
done
[ -x "${ROOTFS}/usr/sbin/blkid" ] || die "missing /usr/sbin/blkid"
cp "${ROOTFS}/usr/sbin/blkid" "${LIVE_INITRAMFS}/bin/blkid"
[ -x "${ROOTFS}/usr/sbin/losetup" ] || die "missing /usr/sbin/losetup"
cp "${ROOTFS}/usr/sbin/losetup" "${LIVE_INITRAMFS}/bin/losetup"
cp "${ROOT}/tools/initramfs/init" "${LIVE_INITRAMFS}/init"
chmod 0755 "${LIVE_INITRAMFS}/init" "${LIVE_INITRAMFS}/bin/"*

# Newc archive with explicit root:root ownership. Keep cpio as the last
# command of the subshell so its exit status is not lost in the pipeline.
(
    cd "${LIVE_INITRAMFS}"
    find . -print0 | LC_ALL=C sort -z | \
        cpio --null -o -H newc --owner=0:0 --quiet > "${INITRAMFS_CPIO}"
)
[ -s "${INITRAMFS_CPIO}" ] || die "initramfs cpio archive is empty"
gzip -9 -c "${INITRAMFS_CPIO}" > "${INITRAMFS}"
rm -f "${INITRAMFS_CPIO}"
[ -s "${INITRAMFS}" ] || die "initramfs not created"
gzip -t "${INITRAMFS}" || die "initramfs is not a valid gzip stream"

_initramfs_list=$(gzip -dc "${INITRAMFS}" | cpio -it 2>/dev/null) || \
    die "cannot list initramfs contents"
for _f in init bin/sh bin/mount bin/losetup bin/switch_root bin/chroot; do
    printf '%s\n' "${_initramfs_list}" | grep -Eq "(^|/)${_f}$" || \
        die "initramfs is missing /${_f}"
done

# SquashFS preserves the full st_mode, including setuid. Verify it explicitly:
# a live root without the setuid bit would boot into a system where doas/sudo
# and passwd cannot work at all.
_squash_list=$(unsquashfs -ll "${SQUASHFS}") || \
    die "cannot list SquashFS contents"
for _suid in usr/bin/doas usr/bin/passwd usr/bin/su usr/bin/fusermount3; do
    printf '%s\n' "${_squash_list}" | \
        grep -Eq "^-rws.*[[:space:]][^[:space:]]*/${_suid}$" || \
        die "setuid bit lost in SquashFS: /${_suid}"
done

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

# Build Limine if any required product is missing. Release tarballs ship
# configure and vendored deps, but no generated GNUmakefile, and all products
# land in bin/.
LIMINE_BIN="${LIMINE_SRC}/bin"
limine_complete() {
    for _f in limine limine-bios.sys limine-bios-cd.bin \
        limine-uefi-cd.bin BOOTX64.EFI; do
        [ -f "${LIMINE_BIN}/${_f}" ] || return 1
    done
    return 0
}
if ! limine_complete; then
    require_cmd clang ld.lld llvm-ar llvm-objcopy llvm-objdump \
        llvm-readelf nasm mformat mcopy "${HOSTCC:-cc}"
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
    run_log limine-make make -C "${LIMINE_SRC}" \
        -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
fi

for _f in limine limine-bios.sys limine-bios-cd.bin \
    limine-uefi-cd.bin BOOTX64.EFI; do
    [ -f "${LIMINE_BIN}/${_f}" ] || die "Missing Limine file: ${LIMINE_BIN}/${_f}"
done
for _f in limine-bios.sys limine-bios-cd.bin limine-uefi-cd.bin; do
    cp "${LIMINE_BIN}/${_f}" "${ISO_DIR}/boot/limine/"
done
cp "${LIMINE_BIN}/BOOTX64.EFI" "${ISO_DIR}/EFI/BOOT/BOOTX64.EFI"

# Limine 8.x config. It is searched for in /boot/limine/limine.conf as well as
# the other documented locations.
LIMINE_CONF_SRC="${ROOT}/boot/limine.conf"
[ -f "${LIMINE_CONF_SRC}" ] || die "Missing Limine config: ${LIMINE_CONF_SRC}"
sed     -e "s|^/[[:space:]]*Miniposix.*$|/${LIMINE_ENTRY_NAME}|"     "${LIMINE_CONF_SRC}" > "${ISO_DIR}/boot/limine/limine.conf"

# The ISO is the live environment. Keep the live marker even if an older
# boot/limine.conf without it is reused: rootfs getty scripts use it to allow
# passwordless root autologin. The installed system never gets this marker.
_limine_conf="${ISO_DIR}/boot/limine/limine.conf"
if ! grep -Eq '^[[:space:]]*cmdline:.*(^|[[:space:]])live([[:space:]]|$)' \
    "${_limine_conf}"; then
    _limine_tmp="${_limine_conf}.new"
    awk '/^[[:space:]]*cmdline:/ {
            if ($0 !~ /(^|[[:space:]])live([[:space:]]|$)/)
                $0 = $0 " live"
         }
         { print }' "${_limine_conf}" > "${_limine_tmp}"
    mv "${_limine_tmp}" "${_limine_conf}"
fi
grep -Eq '^[[:space:]]*cmdline:.*(^|[[:space:]])live([[:space:]]|$)' \
    "${_limine_conf}" || die "Live ISO command line is missing 'live'"

: "${OS_NAME:=Miniposix}"
: "${ISO_NAME:=miniposix-base-x86_64.iso}"
: "${ISO_LABEL:=MINIPOSIX}"
: "${LIMINE_ENTRY_NAME:=Miniposix Base}"

ISO_OUT="${BUILD_DIR}/${ISO_NAME}"
log "Creating hybrid ISO: ${ISO_OUT}"
rm -f "${ISO_OUT}"
run_log xorriso xorriso -as mkisofs \
    -R -r -J \
    -volid "${ISO_LABEL}" \
    -b boot/limine/limine-bios-cd.bin \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    -hfsplus \
    -apm-block-size 2048 \
    --efi-boot boot/limine/limine-uefi-cd.bin \
    -efi-boot-part --efi-boot-image --protective-msdos-label \
    "${ISO_DIR}" -o "${ISO_OUT}"

# Install BIOS stage into the ISO after xorriso has created its filesystem.
run_log limine-bios-install "${LIMINE_BIN}/limine" bios-install "${ISO_OUT}"

[ -s "${ISO_OUT}" ] || die "ISO not created"
log "ISO created: ${ISO_OUT}"
