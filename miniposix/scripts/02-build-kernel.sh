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
