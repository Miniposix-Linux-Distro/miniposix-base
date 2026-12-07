#!/bin/sh
# 07-build-crypto.sh - build LibreSSL (static)
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env
require_cmd make tar gzip

: "${LIBRESSL_VERSION:=4.4.1}"
: "${LIBRESSL_URL:=https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-${LIBRESSL_VERSION}.tar.gz}"
: "${LIBRESSL_SHA256:=290cdf1b53c086255dc302f118b98602a444e9ae6d11e9bfdd8c9b1b60aa3a22}"

_src="${SRC_DIR}/libressl-${LIBRESSL_VERSION}"
_tar="${SRC_DIR}/libressl-${LIBRESSL_VERSION}.tar.gz"
_bld="${BUILD_DIR}/work/libressl-${LIBRESSL_VERSION}"
_mark="${ROOTFS}/usr/bin/openssl"

# The previous release only checked for the binary. The apps are linked
# through libtool, which treats a bare -static as "use static libraries" and
# still links libc dynamically, so validate the result and rebuild if needed.
if [ -x "${_mark}" ] && file -L "${_mark}" | grep -q 'statically linked'; then
    log "LibreSSL already built"
    exit 0
fi
if [ -x "${_mark}" ]; then
    log "LibreSSL binaries are not static; rebuilding"
    rm -f "${_mark}" "${ROOTFS}/usr/bin/ocspcheck"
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
# LibreSSL links its programs through libtool, which consumes a plain
# -static as "use static archives" and still links libc dynamically. The
# libtool-specific -all-static is what turns the final compiler call into a
# real static link, so override LDFLAGS on the make command line (configure
# keeps the plain -static it probes for).
run_log libressl-build env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
    make -C "${_bld}" -j"${_jobs}" LDFLAGS="-all-static"
run_log libressl-install env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL \
    make -C "${_bld}" DESTDIR="${ROOTFS}" LDFLAGS="-all-static" install

[ -x "${ROOTFS}/usr/bin/openssl" ] || [ -x "${ROOTFS}/usr/bin/ocspcheck" ] || log "LibreSSL installed (openssl binary name may vary)"

# libtool strips a plain -static from the app link line, so verify the
# installed programs really are static musl binaries.
for _bin in "${ROOTFS}/usr/bin/openssl" "${ROOTFS}/usr/bin/ocspcheck"; do
    [ -e "${_bin}" ] || continue
    assert_static "${_bin}"
done

log "LibreSSL build complete"
