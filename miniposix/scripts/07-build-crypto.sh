#!/bin/sh
# 07-build-crypto.sh - build LibreSSL (static)
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env
require_cmd make tar gzip

: "${LIBRESSL_VERSION:=4.1.0}"
: "${LIBRESSL_URL:=https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-${LIBRESSL_VERSION}.tar.gz}"
: "${LIBRESSL_SHA256:=0f71c16bd34bdaaccdcb96a5d94a4921bfb612ec6e0eba7a80d8854eefd8bb61}"

_src="${SRC_DIR}/libressl-${LIBRESSL_VERSION}"
_tar="${SRC_DIR}/libressl-${LIBRESSL_VERSION}.tar.gz"
_bld="${BUILD_DIR}/work/libressl-${LIBRESSL_VERSION}"
_mark="${ROOTFS}/usr/bin/openssl"

if [ -x "${_mark}" ]; then
    log "LibreSSL already built"
    exit 0
fi

fetch_verify "${LIBRESSL_URL}" "${_tar}" "${LIBRESSL_SHA256}"
[ -d "${_src}" ] || extract_tar "${_tar}" "${SRC_DIR}"
clean_dir "${_bld}"
ensure_dir "${_bld}" "${ROOTFS}/usr"

log "Configuring LibreSSL"
(
    cd "${_bld}"
    "${_src}/configure" \
        --host="${TARGET}" \
        --prefix=/usr \
        --disable-shared \
        --enable-static \
        --disable-tests \
        CC="${CC}" CFLAGS="-Os -pipe" LDFLAGS="-static" \
        >"${LOG_DIR}/libressl-configure.log" 2>&1
)

[ -f "${_bld}/Makefile" ] || die "LibreSSL configure did not create ${_bld}/Makefile"

log "Building LibreSSL"
_jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
run_log libressl-build env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
    make -C "${_bld}" -j"${_jobs}"
run_log libressl-install env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
    make -C "${_bld}" DESTDIR="${ROOTFS}" install

[ -x "${ROOTFS}/usr/bin/openssl" ] || [ -x "${ROOTFS}/usr/bin/ocspcheck" ] || log "LibreSSL installed (openssl binary name may vary)"

log "LibreSSL build complete"
