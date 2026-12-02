#!/bin/sh
# 06-build-network.sh - build sdhcp and iproute2 (static where feasible)
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env
require_cmd git make

: "${SDHCP_COMMIT:=5f9956c8706215f8b8887c0beb77ed7d1810ec7a}"
: "${IPROUTE2_VERSION:=6.12.0}"
: "${IPROUTE2_URL:=https://www.kernel.org/pub/linux/utils/net/iproute2/iproute2-${IPROUTE2_VERSION}.tar.xz}"
: "${IPROUTE2_SHA256:=bbd141ef7b5d0127cc2152843ba61f274dc32814fa3e0f13e7d07a080bef53d9}"

build_sdhcp() {
    _dir="${SRC_DIR}/sdhcp"
    _mark="${ROOTFS}/usr/sbin/sdhcp"
    [ -x "${_mark}" ] && { log "sdhcp already built"; return 0; }
    git_clone_pin "https://github.com/michaelforney/sdhcp.git" "${_dir}" "${SDHCP_COMMIT}"
    log "Building sdhcp"
    (
        cd "${_dir}"
        make clean >/dev/null 2>&1 || true
        run_log sdhcp-build make CC="${CC}" CFLAGS="-Os -pipe -std=c99 -D_BSD_SOURCE -D_XOPEN_SOURCE=700" LDFLAGS="-static"
        ensure_dir "${ROOTFS}/usr/sbin"
        cp sdhcp "${ROOTFS}/usr/sbin/sdhcp"
        chmod 755 "${ROOTFS}/usr/sbin/sdhcp"
    )
}

build_iproute2() {
    _dir="${SRC_DIR}/iproute2-${IPROUTE2_VERSION}"
    _tar="${SRC_DIR}/iproute2-${IPROUTE2_VERSION}.tar.xz"
    _mark="${ROOTFS}/sbin/ip"
    [ -x "${_mark}" ] && { log "iproute2 already built"; return 0; }
    fetch_verify "${IPROUTE2_URL}" "${_tar}" "${IPROUTE2_SHA256}"
    [ -d "${_dir}" ] || extract_tar "${_tar}" "${SRC_DIR}"
    log "Building iproute2"
    (
        cd "${_dir}"
        # iproute2 is not fully static-friendly; best effort with static flags.
        # Disable features requiring external libs. musl provides setns; skip broken static fallback.
        printf 'TC_CONFIG_NO_XT:=y\nHAVE_MNL:=n\nHAVE_ELF:=n\nHAVE_SELINUX:=n\nHAVE_BERKELEY_DB:=n\nIP_CONFIG_SETNS:=y\nCFLAGS += -DHAVE_SETNS\nCFLAGS += -DHAVE_HANDLE_AT\nCFLAGS += -include limits.h\n' > config.mk
        make clean >/dev/null 2>&1 || true
        # Do not override CFLAGS: iproute2 needs its own -I../include -I../include/uapi.
        run_log iproute2-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" \
            CC="${CC} -static" HOSTCC="cc" AR="${AR}" \
            LDFLAGS="-static" \
            SUBDIRS="lib ip" \
            CONF_COLOR=0 \
            V=1
        ensure_dir "${ROOTFS}/sbin" "${ROOTFS}/usr/sbin"
        cp ip/ip "${ROOTFS}/sbin/ip"
        chmod 755 "${ROOTFS}/sbin/ip"
    )
}

build_sdhcp
build_iproute2

for _b in "${ROOTFS}/usr/sbin/sdhcp" "${ROOTFS}/sbin/ip"; do
    [ -x "${_b}" ] || die "Missing network binary: ${_b}"
done
log "Network tools build complete"
