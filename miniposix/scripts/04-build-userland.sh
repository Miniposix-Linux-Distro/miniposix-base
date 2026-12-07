#!/bin/sh
# 04-build-userland.sh - build sbase, ubase, dash, nawk, libarchive
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env

: "${SBASE_REF:=master}"
: "${UBASE_REF:=master}"
: "${DASH_VERSION:=0.5.13.6}"
: "${DASH_URL:=http://gondor.apana.org.au/~herbert/dash/files/dash-${DASH_VERSION}.tar.gz}"
: "${DASH_SHA256:=26aac476f476cef391c600cb064417d82a5465d8fc7c4fd56158c276e86538c1}"
: "${NAWK_COMMIT:=72e9b56caddb4a6f8d1405315a5183c26b8650a4}"
: "${LIBARCHIVE_VERSION:=3.8.11}"
: "${LIBARCHIVE_URL:=https://www.libarchive.org/downloads/libarchive-${LIBARCHIVE_VERSION}.tar.xz}"
: "${LIBARCHIVE_SHA256:=a3dc0872b1b39da34dc18ef1b944f0f11ffd37425d70ae04be679279f1cf43d2}"

require_cmd git make file

ensure_dir "${ROOTFS}/usr/bin" "${ROOTFS}/bin" "${ROOTFS}/usr/share/man/man1"

build_sbase() {
    _dir="${SRC_DIR}/sbase"
    _marker="${ROOTFS}/usr/bin/.sbase-${SBASE_REF}"
    [ -f "${_marker}" ] && { log "sbase already built"; return 0; }
    git_clone_pin "https://git.suckless.org/sbase" "${_dir}" "${SBASE_REF}"
    log "Building sbase"
    (
        cd "${_dir}"
        make clean >/dev/null 2>&1 || true
        run_log sbase-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" \
            CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
            CFLAGS="-Os -fPIC -pipe -std=c99 -D_XOPEN_SOURCE=700" \
            LDFLAGS="-static" \
            PREFIX=/usr
        run_log sbase-install make PREFIX=/usr DESTDIR="${ROOTFS}" install
    )
    : > "${_marker}"
}

build_ubase() {
    _dir="${SRC_DIR}/ubase"
    _marker="${ROOTFS}/usr/bin/.ubase-${UBASE_REF}"
    [ -f "${_marker}" ] && { log "ubase already built"; return 0; }
    git_clone_pin "https://git.suckless.org/ubase" "${_dir}" "${UBASE_REF}"
    # ubase's mkswap sizes the device with stat(), which reports 0 for block
    # devices. patches/ubase adds the BLKGETSIZE64 fallback that the installer
    # needs to create a swap partition.
    apply_patches "${_dir}" "${ROOT}/patches/ubase"
    log "Building ubase"
    (
        cd "${_dir}"
        make clean >/dev/null 2>&1 || true
        run_log ubase-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" \
            CC="${CC}" AR="${AR}" RANLIB="${RANLIB}" \
            CFLAGS="-Os -fPIC -pipe -std=c99 -D_GNU_SOURCE" \
            LDFLAGS="-static" \
            PREFIX=/usr
        run_log ubase-install make PREFIX=/usr DESTDIR="${ROOTFS}" install
    )
    : > "${_marker}"
}

build_dash() {
    _dir="${SRC_DIR}/dash-${DASH_VERSION}"
    _tar="${SRC_DIR}/dash-${DASH_VERSION}.tar.gz"
    _build="${BUILD_DIR}/work/dash-${DASH_VERSION}"
    _marker="${ROOTFS}/usr/bin/dash"
    [ -x "${_marker}" ] && { log "dash already built"; return 0; }
    fetch_verify "${DASH_URL}" "${_tar}" "${DASH_SHA256}"
    [ -d "${_dir}" ] || extract_tar "${_tar}" "${SRC_DIR}"
    clean_dir "${_build}"
    ensure_dir "${_build}"
    log "Building dash"
    (
        cd "${_build}"
        "${_dir}/configure" \
            --host="${TARGET}" \
            --prefix=/usr \
            --enable-static \
            CC="${CC}" CC_FOR_BUILD="gcc" CFLAGS="-Os -pipe" LDFLAGS="-static" \
            >"${LOG_DIR}/dash-configure.log" 2>&1
        run_log dash-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" CC_FOR_BUILD="gcc"
        run_log dash-install make DESTDIR="${ROOTFS}" install CC_FOR_BUILD="gcc"
    )
    ensure_dir "${ROOTFS}/bin"
    ln -sf ../usr/bin/dash "${ROOTFS}/bin/sh"
    [ -x "${ROOTFS}/usr/bin/dash" ] || die "dash not installed"
}

build_nawk() {
    _dir="${SRC_DIR}/nawk"
    _marker="${ROOTFS}/usr/bin/nawk"
    _commit="${NAWK_COMMIT:-72e9b56caddb4a6f8d1405315a5183c26b8650a4}"
    if [ -x "${_marker}" ] && file "${_marker}" | grep -q "statically linked"; then
        log "nawk already built"
        return 0
    fi
    rm -f "${_marker}"
    git_clone_pin "https://github.com/onetrueawk/awk.git" "${_dir}" "${_commit}"
    log "Building nawk (onetrueawk)"
    (
        cd "${_dir}"
        make clean >/dev/null 2>&1 || true
        # Upstream Makefile can ignore external LDFLAGS; force static via CC and pass HOSTCC for maketab.
        run_log nawk-build make CC="${CC} -static" HOSTCC="gcc" CFLAGS="-Os -pipe -D_ISOC99_SOURCE" LDFLAGS="-static"
        cp a.out "${ROOTFS}/usr/bin/nawk"
        chmod 755 "${ROOTFS}/usr/bin/nawk"
        ln -sf nawk "${ROOTFS}/usr/bin/awk"
    )
    [ -x "${ROOTFS}/usr/bin/nawk" ] || die "nawk not installed"
}

build_bmake() {
    # bmake (NetBSD make) - portable make for target; optional but listed in allowed target tools
    _version="${BMAKE_VERSION:-20260912}"
    _url="${BMAKE_URL:-https://www.crufty.net/ftp/pub/sjg/bmake-${_version}.tar.gz}"
    _sha="${BMAKE_SHA256:-b6bd32964cbe451be2838822c9d200b7c7e76a2a5947c03feb71dc6bd72988bd}"
    _tar="${SRC_DIR}/bmake-${_version}.tar.gz"
    _dir="${SRC_DIR}/bmake"
    _bld="${BUILD_DIR}/work/bmake-${_version}"
    _marker="${ROOTFS}/usr/bin/bmake"
    if [ -x "${_marker}" ] && file "${_marker}" | grep -q "statically linked"; then
        log "bmake already built"
        return 0
    fi
    rm -f "${_marker}"
    if [ -n "${_sha}" ]; then
        fetch_verify "${_url}" "${_tar}" "${_sha}"
    else
        fetch "${_url}" "${_tar}" || { warn "bmake download failed; skipping (set BMAKE_SHA256/BMAKE_URL)"; return 0; }
        warn "BMAKE_SHA256 not set; recording sha256 for audit"
        sha256sum "${_tar}" >&2 || true
    fi
    clean_dir "${_dir}"
    clean_dir "${_bld}"
    ensure_dir "${_dir}" "${_bld}"
    extract_tar "${_tar}" "${_dir}"
    log "Building bmake"
    (
        # bmake tarball extracts into bmake/ usually
        _src="${_dir}/bmake"
        [ -d "${_src}" ] || _src="${_dir}"
        cd "${_src}"
        # boot-strap evaluates VAR=value arguments with eval(1), so pass
        # compiler flags through the environment instead of argv.
        unset MAKEFLAGS MFLAGS MAKELEVEL
        CFLAGS="-Os -pipe" LDFLAGS="-static"
        export CFLAGS LDFLAGS
        if ! run_log bmake-configure sh ./boot-strap \
            --prefix=/usr --objdir "${_bld}" op=build; then
            warn "bmake boot-strap reported failure; checking for a built binary"
        fi
        # boot-strap writes the binary into the object directory.
        _bin="${_bld}/bmake"
        if [ -x "${_bin}" ] && file "${_bin}" | grep -q "statically linked"; then
            cp "${_bin}" "${_marker}"
            chmod 755 "${_marker}"
        else
            warn "bmake binary missing or not statically linked; continuing without bmake"
        fi
    ) || warn "bmake build failed; continuing without bmake"
}

build_libarchive() {
    _dir="${SRC_DIR}/libarchive-${LIBARCHIVE_VERSION}"
    _tar="${SRC_DIR}/libarchive-${LIBARCHIVE_VERSION}.tar.xz"
    _build="${BUILD_DIR}/work/libarchive-${LIBARCHIVE_VERSION}"
    _marker="${ROOTFS}/usr/bin/bsdtar"
    if [ -x "${_marker}" ] && file "${_marker}" | grep -q "statically linked"; then
        log "libarchive already built"
        return 0
    fi
    rm -f "${_marker}"
    fetch_verify "${LIBARCHIVE_URL}" "${_tar}" "${LIBARCHIVE_SHA256}"
    [ -d "${_dir}" ] || extract_tar "${_tar}" "${SRC_DIR}"
    clean_dir "${_build}"
    ensure_dir "${_build}"
    log "Building libarchive (bsdtar/bsdcpio)"
    # Optional compressors become available when 10-build-packages.sh has
    # installed them into the rootfs. libarchive only understands boolean
    # --with-*/--without-* switches and finds the libraries through
    # CPPFLAGS/LDFLAGS, so point it at the staged rootfs explicitly. Disable
    # a codec only when its header is really missing, never fall back to a
    # host library.
    _without_compress=""
    [ -f "${ROOTFS}/usr/include/zlib.h" ] || _without_compress="${_without_compress} --without-zlib"
    [ -f "${ROOTFS}/usr/include/lzma.h" ] || _without_compress="${_without_compress} --without-lzma"
    [ -f "${ROOTFS}/usr/include/zstd.h" ] || _without_compress="${_without_compress} --without-zstd"
    (
        cd "${_build}"
        # shellcheck disable=SC2086
        "${_dir}/configure" \
            --host="${TARGET}" \
            --prefix=/usr \
            --disable-shared \
            --enable-static \
            --without-xml2 \
            --without-nettle \
            --without-openssl \
            --without-expat \
            ${_without_compress} \
            CC="${CC} -static" CFLAGS="-Os -pipe" \
            CPPFLAGS="-I${ROOTFS}/usr/include" \
            LDFLAGS="-static -L${ROOTFS}/usr/lib" \
            >"${LOG_DIR}/libarchive-configure.log" 2>&1
        run_log libarchive-build make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" \
            LDFLAGS="-all-static -L${ROOTFS}/usr/lib"
        run_log libarchive-install make DESTDIR="${ROOTFS}" install
    )
    [ -x "${ROOTFS}/usr/bin/bsdtar" ] || die "bsdtar not installed"

    # sbase's tar cannot decompress gzip/xz/zstd streams. bsdtar handles all
    # of them (zlib/liblzma/libzstd are linked in by 10-build-packages.sh),
    # so it becomes the system tar, including for /bin-only PATHs.
    rm -f "${ROOTFS}/usr/bin/tar"
    ln -sf bsdtar "${ROOTFS}/usr/bin/tar"
    ensure_dir "${ROOTFS}/bin"
    rm -f "${ROOTFS}/bin/tar"
    ln -sf ../usr/bin/bsdtar "${ROOTFS}/bin/tar"
}

build_sbase
build_ubase
build_dash
build_nawk
build_libarchive
build_bmake

log "Verifying static linkage for key userland binaries"
for _b in "${ROOTFS}/usr/bin/dash" "${ROOTFS}/usr/bin/nawk" \
    "${ROOTFS}/usr/bin/bsdtar" "${ROOTFS}/usr/bin/bmake"; do
    if [ -f "${_b}" ]; then
        assert_static "${_b}"
    fi
done
# spot-check some sbase binaries
for _b in "${ROOTFS}/usr/bin/ls" "${ROOTFS}/bin/ls" "${ROOTFS}/usr/bin/cat"; do
    if [ -f "${_b}" ]; then
        assert_static "${_b}"
        break
    fi
done

log "Userland build complete"
