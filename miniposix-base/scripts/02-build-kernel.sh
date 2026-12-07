#!/bin/sh
# 02-build-kernel.sh - build Linux kernel and install headers for x86_64
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

: "${KERNEL_VERSION:=6.12.63}"
: "${KERNEL_MAJOR:=6.x}"
: "${KERNEL_URL:=https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_MAJOR}/linux-${KERNEL_VERSION}.tar.xz}"
: "${KERNEL_SHA256:=9502c5ffe4b894383c97abfccf74430a84732f04ee476b9c0d87635b29df7db3}"

setup_cross_env

KERNEL_SRC="${SRC_DIR}/linux-${KERNEL_VERSION}"
KERNEL_TAR="${SRC_DIR}/linux-${KERNEL_VERSION}.tar.xz"
KERNEL_BUILD="${BUILD_DIR}/kernel/linux-${KERNEL_VERSION}"
VMLINUX_OUT="${BOOT_DIR}/vmlinuz"
MARKER="${BUILD_DIR}/.kernel-${KERNEL_VERSION}-built"

if [ -f "${MARKER}" ] && [ -f "${VMLINUX_OUT}" ]; then
    log "Kernel already built: ${VMLINUX_OUT}"
    exit 0
fi

require_cmd make gcc bc bison flex perl tar xz file

log "Fetching Linux kernel ${KERNEL_VERSION}"
fetch_verify "${KERNEL_URL}" "${KERNEL_TAR}" "${KERNEL_SHA256}"

if [ ! -d "${KERNEL_SRC}" ]; then
    log "Extracting kernel source"
    extract_tar "${KERNEL_TAR}" "${SRC_DIR}"
fi

# The kernel can draw the boot logo as soon as fbcon is initialised, which is
# before the initramfs is unpacked.  The initramfs here is the whole rootfs,
# so waiting for /sbin/fbsplash would leave the screen black for many seconds.
# Generate the same logo fbsplash uses and place it at the same height.
apply_patches "${KERNEL_SRC}" "${ROOT}/patches/linux"
SPLASH_LOGO="${SPLASH_LOGO:-${ROOT}/assets/logo.png}"
[ -f "${SPLASH_LOGO}" ] || die "Splash logo not found: ${SPLASH_LOGO}"
require_cmd python3
log "Generating kernel boot logo: ${SPLASH_LOGO}"
python3 "${ROOT}/tools/fbsplash/mksplash-logo.py" \
    "${SPLASH_LOGO}" \
    "${KERNEL_SRC}/drivers/video/logo/logo_linux_clut224.ppm" 200

ensure_dir "${KERNEL_BUILD}" "${BOOT_DIR}" "${ROOTFS}/usr"

log "Configuring kernel"
# Start from arch defconfig, then merge our minimal fragment
run_log kernel-defconfig make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=x86_64 CROSS_COMPILE="${CROSS_COMPILE}" x86_64_defconfig
if [ -f "${KERNEL_SRC}/scripts/kconfig/merge_config.sh" ]; then
    # shellcheck disable=SC2016
    run_log kernel-merge sh -c 'command -v bash >/dev/null 2>&1 || exit 1; bash "$1" -m -O "$2" "$3" "$4"' _ "${KERNEL_SRC}/scripts/kconfig/merge_config.sh" "${KERNEL_BUILD}" "${KERNEL_BUILD}/.config" "${ROOT}/config/kernel/x86_64_defconfig"
else
    # Fallback: append fragment and resolve with olddefconfig
    cat "${ROOT}/config/kernel/x86_64_defconfig" >> "${KERNEL_BUILD}/.config"
fi
run_log kernel-olddefconfig make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=x86_64 CROSS_COMPILE="${CROSS_COMPILE}" olddefconfig

# olddefconfig silently drops fragment options whose dependencies are not
# satisfied (a defconfig without USB/FB support made the kernel unbootable on
# real hardware while still producing a valid ISO). Fail loudly instead of
# shipping a kernel that lost the storage, USB or console drivers.
for _opt in \
    CONFIG_DEVTMPFS CONFIG_TMPFS CONFIG_UNIX98_PTYS \
    CONFIG_ATA CONFIG_SATA_AHCI CONFIG_BLK_DEV_NVME CONFIG_BLK_DEV_SD \
    CONFIG_EXT4_FS CONFIG_VFAT_FS CONFIG_EFI_PARTITION \
    CONFIG_ISO9660_FS CONFIG_SQUASHFS CONFIG_SQUASHFS_ZSTD CONFIG_OVERLAY_FS \
    CONFIG_BLK_DEV_LOOP \
    CONFIG_USB CONFIG_USB_STORAGE CONFIG_USB_HID CONFIG_INPUT_EVDEV \
    CONFIG_E1000E CONFIG_R8169 CONFIG_VIRTIO_BLK CONFIG_VIRTIO_NET \
    CONFIG_FB CONFIG_FB_EFI CONFIG_FB_VESA CONFIG_FRAMEBUFFER_CONSOLE \
    CONFIG_DRM_KMS_HELPER CONFIG_DRM_FBDEV_EMULATION CONFIG_DRM_VIRTIO_GPU \
    CONFIG_DRM_I915 CONFIG_DRM_AMDGPU CONFIG_DRM_VGEM \
    CONFIG_LOGO CONFIG_LOGO_LINUX_CLUT224 \
    CONFIG_SERIAL_8250_CONSOLE CONFIG_BLK_DEV_INITRD \
    CONFIG_FUSE_FS CONFIG_CUSE CONFIG_VIRTIO_FS \
    CONFIG_UIO CONFIG_UIO_PDRV_GENIRQ CONFIG_UIO_DMEM_GENIRQ \
    CONFIG_UIO_PCI_GENERIC; do
    grep -q "^${_opt}=y" "${KERNEL_BUILD}/.config" || \
        die "kernel config lost required option ${_opt}; check config/kernel/x86_64_defconfig"
done

# Need at least one simple framebuffer path for Limine/GOP handoff.
grep -Eq '^CONFIG_FB_SIMPLE=y|^CONFIG_DRM_SIMPLEDRM=y' "${KERNEL_BUILD}/.config" || \
    die "kernel config lost simple framebuffer driver (FB_SIMPLE or DRM_SIMPLEDRM)"

log "Building kernel bzImage"
run_log kernel-build make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=x86_64 CROSS_COMPILE="${CROSS_COMPILE}" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" bzImage

BZIMAGE="${KERNEL_BUILD}/arch/x86/boot/bzImage"
[ -f "${BZIMAGE}" ] || die "bzImage not found at ${BZIMAGE}"
cp "${BZIMAGE}" "${VMLINUX_OUT}"

log "Installing kernel headers"
run_log kernel-headers make -C "${KERNEL_SRC}" O="${KERNEL_BUILD}" ARCH=x86_64 CROSS_COMPILE="${CROSS_COMPILE}" INSTALL_HDR_PATH="${ROOTFS}/usr" headers_install

file "${VMLINUX_OUT}" | grep -qi 'linux kernel.*x86' || die "bzImage sanity check failed: $(file "${VMLINUX_OUT}")"

: > "${MARKER}"
log "Kernel built: ${VMLINUX_OUT}"
