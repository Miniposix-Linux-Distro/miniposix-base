#!/bin/sh
# 05-build-init.sh - build skarnet init stack and mdevd
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env

require_cmd make git

: "${SKALIBS_VERSION:=2.16.0.0}"
: "${SKALIBS_URL:=https://skarnet.org/software/skalibs/skalibs-${SKALIBS_VERSION}.tar.gz}"
: "${SKALIBS_SHA256:=90a3deda94a40d7d6a4495fe6feaf91c0185e0428d59cbd150a1a468741269aa}"
: "${EXECLINE_VERSION:=2.10.0.0}"
: "${EXECLINE_URL:=https://skarnet.org/software/execline/execline-${EXECLINE_VERSION}.tar.gz}"
: "${EXECLINE_SHA256:=561be2ce578604644e2263a889bbdf4736e7980401ee88556a7f9017c166dbab}"
: "${S6_VERSION:=2.15.1.1}"
: "${S6_URL:=https://skarnet.org/software/s6/s6-${S6_VERSION}.tar.gz}"
: "${S6_SHA256:=62080839eb5b04d51efd4ef6e7b43e29b5d0576efce9eb319ace32ea90c05931}"
: "${S6_LINUX_INIT_VERSION:=1.2.0.2}"
: "${S6_LINUX_INIT_URL:=https://skarnet.org/software/s6-linux-init/s6-linux-init-${S6_LINUX_INIT_VERSION}.tar.gz}"
: "${S6_LINUX_INIT_SHA256:=6fad014da162c0c81924197c57d16e1a75c133b34a20e423431a1b741e907b1d}"
: "${MDEVD_VERSION:=0.1.8.2}"
: "${MDEVD_URL:=https://skarnet.org/software/mdevd/mdevd-${MDEVD_VERSION}.tar.gz}"
: "${MDEVD_SHA256:=ce1ae0149b6a57a34f608218fd6181aa6aa68135cac2f4d931b5b417b072e244}"
 : "${S6_RC_VERSION:=0.8.0.2}"
: "${S6_RC_URL:=https://skarnet.org/software/s6-rc/s6-rc-${S6_RC_VERSION}.tar.gz}"
: "${S6_RC_SHA256:=2fc0fcfe1e74b404b132a978eb316668c8bcdbc1104b3b0fe702a3d2d76caef5}"


ensure_dir "${ROOTFS}/usr"

fetch_extract() {
    _url=$1 _tar=$2 _sha=$3 _dir=$4
    fetch_verify "${_url}" "${_tar}" "${_sha}"
    [ -d "${_dir}" ] || extract_tar "${_tar}" "${SRC_DIR}"
}

build_skalibs() {
    _src="${SRC_DIR}/skalibs-${SKALIBS_VERSION}"
    _bld="${BUILD_DIR}/work/skalibs-${SKALIBS_VERSION}"
    _mark="${ROOTFS}/usr/lib/skalibs/libskarnet.a"
    [ -f "${_mark}" ] && { log "skalibs already built"; return 0; }
    fetch_extract "${SKALIBS_URL}" "${SRC_DIR}/skalibs-${SKALIBS_VERSION}.tar.gz" "${SKALIBS_SHA256}" "${_src}"
    clean_dir "${_bld}"
    cp -a "${_src}" "${_bld}"
    log "Building skalibs"
    (
        cd "${_bld}"
        ./configure \
            --host="${TARGET}" \
            --prefix=/usr \
            --libdir=/usr/lib/skalibs \
            --sysdepdir=/usr/lib/skalibs/sysdeps \
            --enable-static-libc \
            --disable-shared \
            --with-default-path=/usr/bin:/bin \
            --with-sysdep-devurandom=yes \
            --with-sysdep-posixspawnearlyreturn=no \
            --with-sysdep-procselfexe=/proc/self/exe \
            --with-sysdep-selectinfinite=yes \
            CC="${CC}" \
            >"${LOG_DIR}/skalibs-configure.log" 2>&1
        run_log skalibs-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        # skalibs installs headers through timestamped make rules. The files in
        # a release tarball carry their upstream mtimes, which are older than
        # headers installed by a previous build, so make would keep the stale
        # ones and the next component would compile against the old API.
        rm -rf "${ROOTFS}/usr/include/skalibs"
        run_log skalibs-install make DESTDIR="${ROOTFS}" install
    )
}

build_execline() {
    _src="${SRC_DIR}/execline-${EXECLINE_VERSION}"
    _bld="${BUILD_DIR}/work/execline-${EXECLINE_VERSION}"
    _mark="${ROOTFS}/usr/bin/execlineb"
    [ -x "${_mark}" ] && { log "execline already built"; return 0; }
    fetch_extract "${EXECLINE_URL}" "${SRC_DIR}/execline-${EXECLINE_VERSION}.tar.gz" "${EXECLINE_SHA256}" "${_src}"
    clean_dir "${_bld}"
    cp -a "${_src}" "${_bld}"
    log "Building execline"
    (
        cd "${_bld}"
        ./configure \
            --host="${TARGET}" \
            --prefix=/usr \
            --with-sysdeps="${ROOTFS}/usr/lib/skalibs/sysdeps" \
            --with-include="${ROOTFS}/usr/include" \
            --with-lib="${ROOTFS}/usr/lib/skalibs" \
            --with-lib="${ROOTFS}/usr/lib" \
            --with-lib="${ROOTFS}/lib" \
            --with-dynlib="${ROOTFS}/usr/lib" \
            --with-dynlib="${ROOTFS}/lib" \
            --enable-static \
            --disable-shared \
            --enable-allstatic \
            --enable-static-libc \
            CC="${CC}" \
            >"${LOG_DIR}/execline-configure.log" 2>&1
        run_log execline-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        run_log execline-install make DESTDIR="${ROOTFS}" install
    )
}

build_s6() {
    _src="${SRC_DIR}/s6-${S6_VERSION}"
    _bld="${BUILD_DIR}/work/s6-${S6_VERSION}"
    _mark="${ROOTFS}/usr/bin/s6-svscan"
    [ -x "${_mark}" ] && { log "s6 already built"; return 0; }
    fetch_extract "${S6_URL}" "${SRC_DIR}/s6-${S6_VERSION}.tar.gz" "${S6_SHA256}" "${_src}"
    clean_dir "${_bld}"
    cp -a "${_src}" "${_bld}"
    log "Building s6"
    (
        cd "${_bld}"
        ./configure \
            --host="${TARGET}" \
            --prefix=/usr \
            --with-sysdeps="${ROOTFS}/usr/lib/skalibs/sysdeps" \
            --with-include="${ROOTFS}/usr/include" \
            --with-lib="${ROOTFS}/usr/lib/skalibs" \
            --with-lib="${ROOTFS}/usr/lib" \
            --with-lib="${ROOTFS}/lib" \
            --with-dynlib="${ROOTFS}/usr/lib" \
            --with-dynlib="${ROOTFS}/lib" \
            --enable-static \
            --disable-shared \
            --enable-allstatic \
            --enable-static-libc \
            CC="${CC}" \
            >"${LOG_DIR}/s6-configure.log" 2>&1
        run_log s6-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        # Same timestamped-header issue as skalibs: s6-rc compiles against the
        # s6 headers, so stale ones make the build fail on a new enum value.
        rm -rf "${ROOTFS}/usr/include/s6"
        run_log s6-install make DESTDIR="${ROOTFS}" install
    )
}

build_s6_rc() {
    _src="${SRC_DIR}/s6-rc-${S6_RC_VERSION}"
    _bld="${BUILD_DIR}/work/s6-rc-${S6_RC_VERSION}"
    _mark="${ROOTFS}/usr/bin/s6-rc"
    [ -x "${_mark}" ] && { log "s6-rc already built"; return 0; }
    fetch_extract "${S6_RC_URL}" "${SRC_DIR}/s6-rc-${S6_RC_VERSION}.tar.gz" "${S6_RC_SHA256}" "${_src}"
    clean_dir "${_bld}"
    cp -a "${_src}" "${_bld}"
    log "Building s6-rc"
    (
        cd "${_bld}"
        ./configure \
            --host="${TARGET}" \
            --prefix=/usr \
            --with-sysdeps="${ROOTFS}/usr/lib/skalibs/sysdeps" \
            --with-include="${ROOTFS}/usr/include" \
            --with-lib="${ROOTFS}/usr/lib/skalibs" \
            --with-lib="${ROOTFS}/usr/lib" \
            --with-lib="${ROOTFS}/lib" \
            --with-dynlib="${ROOTFS}/usr/lib" \
            --with-dynlib="${ROOTFS}/lib" \
            --enable-static \
            --disable-shared \
            --enable-allstatic \
            --enable-static-libc \
            CC="${CC}" \
            >"${LOG_DIR}/s6-rc-configure.log" 2>&1
        run_log s6-rc-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        run_log s6-rc-install make DESTDIR="${ROOTFS}" install
    )
}

build_s6_linux_init() {
    _src="${SRC_DIR}/s6-linux-init-${S6_LINUX_INIT_VERSION}"
    _bld="${BUILD_DIR}/work/s6-linux-init-${S6_LINUX_INIT_VERSION}"
    _mark="${ROOTFS}/usr/bin/s6-linux-init-maker"
    [ -x "${_mark}" ] && { log "s6-linux-init already built"; return 0; }
    fetch_extract "${S6_LINUX_INIT_URL}" "${SRC_DIR}/s6-linux-init-${S6_LINUX_INIT_VERSION}.tar.gz" "${S6_LINUX_INIT_SHA256}" "${_src}"
    clean_dir "${_bld}"
    cp -a "${_src}" "${_bld}"
    log "Building s6-linux-init"
    (
        cd "${_bld}"
        ./configure \
            --host="${TARGET}" \
            --prefix=/usr \
            --with-sysdeps="${ROOTFS}/usr/lib/skalibs/sysdeps" \
            --with-include="${ROOTFS}/usr/include" \
            --with-lib="${ROOTFS}/usr/lib/skalibs" \
            --with-lib="${ROOTFS}/usr/lib" \
            --with-lib="${ROOTFS}/lib" \
            --with-dynlib="${ROOTFS}/usr/lib" \
            --with-dynlib="${ROOTFS}/lib" \
            --enable-static \
            --disable-shared \
            --enable-allstatic \
            --enable-static-libc \
            CC="${CC}" \
            >"${LOG_DIR}/s6-linux-init-configure.log" 2>&1
        run_log s6-linux-init-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        run_log s6-linux-init-install make DESTDIR="${ROOTFS}" install
    )
}

build_mdevd() {
    _src="${SRC_DIR}/mdevd-${MDEVD_VERSION}"
    _bld="${BUILD_DIR}/work/mdevd-${MDEVD_VERSION}"
    _mark="${ROOTFS}/usr/bin/mdevd"
    [ -x "${_mark}" ] && { log "mdevd already built"; return 0; }
    fetch_extract "${MDEVD_URL}" "${SRC_DIR}/mdevd-${MDEVD_VERSION}.tar.gz" "${MDEVD_SHA256}" "${_src}"
    clean_dir "${_bld}"
    cp -a "${_src}" "${_bld}"
    log "Building mdevd"
    (
        cd "${_bld}"
        ./configure \
            --host="${TARGET}" \
            --prefix=/usr \
            --with-sysdeps="${ROOTFS}/usr/lib/skalibs/sysdeps" \
            --with-include="${ROOTFS}/usr/include" \
            --with-lib="${ROOTFS}/usr/lib/skalibs" \
            --with-lib="${ROOTFS}/usr/lib" \
            --with-lib="${ROOTFS}/lib" \
            --with-dynlib="${ROOTFS}/usr/lib" \
            --with-dynlib="${ROOTFS}/lib" \
            --enable-static \
            --disable-shared \
            --enable-allstatic \
            --enable-static-libc \
            CC="${CC}" \
            >"${LOG_DIR}/mdevd-configure.log" 2>&1
        run_log mdevd-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
        run_log mdevd-install make DESTDIR="${ROOTFS}" install
    )
}

build_skalibs
build_execline
build_s6
build_s6_rc
build_s6_linux_init
build_mdevd

log "Init stack build complete"
