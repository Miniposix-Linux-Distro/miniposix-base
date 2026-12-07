#!/bin/sh
# 03-build-libc.sh - install musl libc headers and static library into rootfs
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

: "${MUSL_VERSION:=1.2.6}"
: "${MUSL_URL:=https://musl.libc.org/releases/musl-${MUSL_VERSION}.tar.gz}"
# musl 1.2.6 sha256 (same release used by the musl-cross-make toolchain)
: "${MUSL_SHA256:=d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a}"

setup_cross_env

MUSL_SRC="${SRC_DIR}/musl-${MUSL_VERSION}"
MUSL_TAR="${SRC_DIR}/musl-${MUSL_VERSION}.tar.gz"
MUSL_BUILD="${BUILD_DIR}/work/musl-${MUSL_VERSION}"
MARKER="${ROOTFS}/usr/lib/libc.a"

if [ -f "${MARKER}" ]; then
    log "musl libc already installed in rootfs"
    exit 0
fi

require_cmd make gcc tar gzip

fetch_verify "${MUSL_URL}" "${MUSL_TAR}" "${MUSL_SHA256}"
if [ -d "${ROOT}/patches/musl" ]; then
    # Re-extract so the patch set is applied to a pristine tree; the applied
    # patch markers below make this idempotent for unchanged patches.
    clean_dir "${MUSL_SRC}"
fi
if [ ! -d "${MUSL_SRC}" ]; then
    extract_tar "${MUSL_TAR}" "${SRC_DIR}"
fi
if [ -d "${ROOT}/patches/musl" ]; then
    apply_patches "${MUSL_SRC}" "${ROOT}/patches/musl"
fi

clean_dir "${MUSL_BUILD}"
ensure_dir "${MUSL_BUILD}" "${ROOTFS}/usr"

log "Configuring musl ${MUSL_VERSION}"
(
    cd "${MUSL_BUILD}"
    "${MUSL_SRC}/configure" \
        --prefix=/usr \
        --target="${TARGET}" \
        --disable-shared \
        --enable-static \
        CC="${CC}" \
        CROSS_COMPILE="${CROSS_COMPILE}" \
        >"${LOG_DIR}/musl-configure.log" 2>&1
)

log "Building musl"
run_log musl-build make -C "${MUSL_BUILD}" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"

log "Installing musl into rootfs"
run_log musl-install make -C "${MUSL_BUILD}" DESTDIR="${ROOTFS}" install

[ -f "${ROOTFS}/usr/lib/libc.a" ] || die "musl libc.a not installed"
log "musl libc installed"
