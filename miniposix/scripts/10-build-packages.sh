#!/bin/sh
# 10-build-packages.sh - storage, archive, network and bootloader packages
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env
require_cmd make tar gzip xz tic sha256sum meson ninja

: "${ZLIB_VERSION:=1.4}"
: "${ZLIB_URL:=https://zlib.net/fossils/zlib-${ZLIB_VERSION}.tar.gz}"
: "${ZLIB_SHA256:=02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584}"
: "${XZ_VERSION:=5.8.5}"
: "${XZ_URL:=https://github.com/tukaani-project/xz/releases/download/v${XZ_VERSION}/xz-${XZ_VERSION}.tar.xz}"
: "${XZ_SHA256:=753b33d20371fc0765e202763ef7771000b255fcb0b73951cf8c2baa86be47d2}"
: "${FUSE3_VERSION:=3.18.3}"
: "${FUSE3_URL:=https://github.com/libfuse/libfuse/releases/download/fuse-${FUSE3_VERSION}/fuse-${FUSE3_VERSION}.tar.gz}"
: "${FUSE3_SHA256:=bcd19582c5e30f7fe45dd86a5540e998590aa01903afc7ebcbeea6c8ac5421ee}"
: "${ZSTD_VERSION:=1.6.0}"
: "${ZSTD_URL:=https://github.com/facebook/zstd/releases/download/v${ZSTD_VERSION}/zstd-${ZSTD_VERSION}.tar.gz}"
: "${ZSTD_SHA256:=2ba599ae2a257976278e7e71e998433a387bfd18aa7b78678229fd5d84f5e9b8}"
: "${CURL_VERSION:=8.23.0}"
: "${CURL_URL:=https://curl.se/download/curl-${CURL_VERSION}.tar.xz}"
: "${CURL_SHA256:=8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5}"
: "${GIT_VERSION:=2.56.1}"
: "${GIT_URL:=https://www.kernel.org/pub/software/scm/git/git-${GIT_VERSION}.tar.xz}"
: "${GIT_SHA256:=f0b0bf89264b9bd2e1c640363e7529643989da76281600473c50745cd34a607f}"
: "${UTIL_LINUX_VERSION:=2.42.4}"
: "${UTIL_LINUX_URL:=https://www.kernel.org/pub/linux/utils/util-linux/v2.42/util-linux-${UTIL_LINUX_VERSION}.tar.xz}"
: "${UTIL_LINUX_SHA256:=fbd62a100ab7bb8746ba0661255c3c48185b1e9021507c624da01fbc696330ec}"
: "${E2FSPROGS_VERSION:=1.47.4}"
: "${E2FSPROGS_URL:=https://www.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v${E2FSPROGS_VERSION}/e2fsprogs-${E2FSPROGS_VERSION}.tar.gz}"
: "${E2FSPROGS_SHA256:=da274408bebbfd13a5a2fc3cfc66e3ffff17c48534673aa67f88d49b99123b96}"
: "${DOSFSTOOLS_VERSION:=4.2}"
: "${DOSFSTOOLS_URL:=https://github.com/dosfstools/dosfstools/releases/download/v${DOSFSTOOLS_VERSION}/dosfstools-${DOSFSTOOLS_VERSION}.tar.gz}"
: "${DOSFSTOOLS_SHA256:=64926eebf90092dca21b14259a5301b7b98e7b1943e8a201c7d726084809b527}"
: "${LIMINE_VERSION:=8.7.0}"
: "${LIMINE_URL:=https://github.com/limine-bootloader/limine/releases/download/v${LIMINE_VERSION}/limine-${LIMINE_VERSION}.tar.gz}"
: "${LIMINE_SHA256:=a70a11f69b4ca5d85d11efca6f273eb26bfda0d22ab49f4bd0a15d7fafe0d047}"
: "${VIS_COMMIT:=4f482fe5052d3b6b05480bd4ada19b2773e8a90b}"
: "${VIS_URL:=https://github.com/martanne/vis/archive/${VIS_COMMIT}.tar.gz}"
: "${VIS_SHA256:=2334797b0ef35b60c767cf44fb42269e1e277647ba350be170199b47bde0cb0a}"
: "${GZIP_VERSION:=1.15}"
: "${GZIP_URL:=https://ftp.gnu.org/gnu/gzip/gzip-${GZIP_VERSION}.tar.xz}"
: "${GZIP_SHA256:=9aa0cc780dec156b8282844833b342ab7cb08c25d2cd9a1869cdd0df31deff48}"
: "${OPENDOAS_VERSION:=6.8.2}"
: "${OPENDOAS_URL:=https://github.com/Duncaen/OpenDoas/releases/download/v${OPENDOAS_VERSION}/opendoas-${OPENDOAS_VERSION}.tar.xz}"
: "${OPENDOAS_SHA256:=4e98828056d6266bd8f2c93e6ecf12a63a71dbfd70a5ea99ccd4ab6d0745adf0}"
: "${DIFFUTILS_VERSION:=3.12}"
: "${DIFFUTILS_URL:=https://ftp.gnu.org/gnu/diffutils/diffutils-${DIFFUTILS_VERSION}.tar.xz}"
: "${DIFFUTILS_SHA256:=7c8b7f9fc8609141fdea9cece85249d308624391ff61dedaf528fcb337727dfd}"
: "${PATCH_VERSION:=2.8.1}"
: "${PATCH_URL:=https://ftp.gnu.org/gnu/patch/patch-${PATCH_VERSION}.tar.xz}"
: "${PATCH_SHA256:=3240c7959c5347c8ed347e3c4201c0337bf4240d5cf09d68889e58eeaba30e17}"
: "${BYACC_COMMIT:=t20260126}"
: "${BYACC_URL:=https://github.com/ThomasDickey/byacc-snapshots/archive/refs/tags/${BYACC_COMMIT}.tar.gz}"
: "${BYACC_SHA256:=a01671a0227a8beb18a9f67417e6f99bb72c49a79a14ebb61c140d6e17a58420}"

export CFLAGS="${CFLAGS:--Os -pipe}"
export LDFLAGS="${LDFLAGS:--static}"
# packages/vis/build and packages/byacc/build enter commit/tag-named source
# directories, which fetch_extract cannot derive from the tarball name.
export VIS_COMMIT
export BYACC_COMMIT

ensure_dir "${ROOTFS}/usr/bin" "${ROOTFS}/usr/sbin" "${ROOTFS}/usr/lib" \
    "${ROOTFS}/usr/include" "${ROOTFS}/usr/share/limine" "${ROOTFS}/usr/lib/pkgconfig"

fetch_extract() {
    _url=$1
    _sha=$2
    _tar="${SRC_DIR}/$(basename "${_url}")"
    fetch_verify "${_url}" "${_tar}" "${_sha}"
    _dir="${SRC_DIR}/$(basename "${_tar}" | sed 's/\.tar\.[a-z]*$//')"
    [ -d "${_dir}" ] || extract_tar "${_tar}" "${SRC_DIR}"
}

build_recipe() {
    _name=$1
    _marker=$2
    if [ -e "${_marker}" ]; then
        log "${_name} already built"
        return 0
    fi
    log "Building ${_name}"
    (cd "${SRC_DIR}" && DESTDIR="${ROOTFS}" PKG_NAME="${_name}" \
        sh "${ROOT}/packages/${_name}/build")
}

log "Fetching extra package sources"
fetch_extract "${ZLIB_URL}" "${ZLIB_SHA256}"
fetch_extract "${XZ_URL}" "${XZ_SHA256}"
fetch_extract "${ZSTD_URL}" "${ZSTD_SHA256}"
fetch_extract "${FUSE3_URL}" "${FUSE3_SHA256}"
fetch_extract "${CURL_URL}" "${CURL_SHA256}"
fetch_extract "${GIT_URL}" "${GIT_SHA256}"
fetch_extract "${UTIL_LINUX_URL}" "${UTIL_LINUX_SHA256}"
fetch_extract "${E2FSPROGS_URL}" "${E2FSPROGS_SHA256}"
fetch_extract "${DOSFSTOOLS_URL}" "${DOSFSTOOLS_SHA256}"
fetch_extract "${LIMINE_URL}" "${LIMINE_SHA256}"
fetch_extract "${GZIP_URL}" "${GZIP_SHA256}"
fetch_extract "${OPENDOAS_URL}" "${OPENDOAS_SHA256}"
fetch_extract "${DIFFUTILS_URL}" "${DIFFUTILS_SHA256}"
fetch_extract "${PATCH_URL}" "${PATCH_SHA256}"

# byacc is fetched from a snapshot tag, so its archive name (the tag) does not
# match the extracted directory. Handle it like vis instead of via fetch_extract.
BYACC_TAR="${SRC_DIR}/byacc-${BYACC_COMMIT}.tar.gz"
fetch_verify "${BYACC_URL}" "${BYACC_TAR}" "${BYACC_SHA256}"
[ -d "${SRC_DIR}/byacc-snapshots-${BYACC_COMMIT}" ] || \
    extract_tar "${BYACC_TAR}" "${SRC_DIR}"

# vis is pinned to a master commit rather than the v0.9 tag because that tag
# still requires an external libtermkey; current master vendors termkey and
# unibilium in external/. Keep it out of fetch_extract because the GitHub
# archive basename (the commit hash) differs from the extracted directory.
VIS_TAR="${SRC_DIR}/vis-${VIS_COMMIT}.tar.gz"
fetch_verify "${VIS_URL}" "${VIS_TAR}" "${VIS_SHA256}"
[ -d "${SRC_DIR}/vis-${VIS_COMMIT}" ] || extract_tar "${VIS_TAR}" "${SRC_DIR}"

build_recipe zlib "${ROOTFS}/usr/lib/libz.a"
build_recipe xz "${ROOTFS}/usr/lib/liblzma.a"
build_recipe zstd "${ROOTFS}/usr/lib/libzstd.a"
build_recipe fuse3 "${ROOTFS}/usr/lib/libfuse3.a"
build_recipe gzip "${ROOTFS}/usr/bin/gzip"

# libarchive is first built by 04 without the optional compressors. Rebuild it
# unconditionally now that zlib, liblzma and libzstd are available, so bsdtar
# always handles .tar.gz, .tar.xz and .tar.zst. 04 skips its other packages via
# their markers, so this costs a single libarchive build.
rm -f "${ROOTFS}/usr/bin/bsdtar" "${ROOTFS}/usr/bin/bsdcpio"
log "Rebuilding libarchive with zlib/lzma/zstd support"
sh "${SCRIPT_DIR}/04-build-userland.sh"

# A bsdtar without the optional compressors silently falls back to spawning
# external programs (which do not exist for zstd), so verify the built-in
# filters instead of assuming the rebuild picked them up.
if [ "$(uname -m 2>/dev/null || true)" = "x86_64" ]; then
    _bsdtar_features=$("${ROOTFS}/usr/bin/bsdtar" --version 2>&1 || true)
    for _fmt in zlib liblzma libzstd; do
        printf '%s\n' "${_bsdtar_features}" | grep -q "${_fmt}" || \
            die "bsdtar lacks built-in ${_fmt} support: ${_bsdtar_features}"
    done
    log "bsdtar compression support: OK"
fi

# Rebuild curl once if it was compiled with the previous CA bundle path.
if [ -x "${ROOTFS}/usr/bin/curl" ] && \
    ! grep -aq '/etc/ssl/cert.pem' "${ROOTFS}/usr/bin/curl"; then
    log "Rebuilding curl with the new CA bundle path"
    rm -f "${ROOTFS}/usr/bin/curl"
fi

build_recipe curl "${ROOTFS}/usr/bin/curl"

# git without libcurl has no git-remote-https, so any https:// clone fails with
# "remote-https is not a git command". Force a rebuild when the helper is
# missing from an older rootfs.
if [ -x "${ROOTFS}/usr/bin/git" ] && \
    [ ! -x "${ROOTFS}/usr/libexec/git-core/git-remote-https" ]; then
    log "Rebuilding git with libcurl support (git-remote-https missing)"
    rm -f "${ROOTFS}/usr/bin/git"
fi
build_recipe git "${ROOTFS}/usr/bin/git"
build_recipe stty "${ROOTFS}/usr/bin/stty"
build_recipe more "${ROOTFS}/usr/bin/more"
build_recipe terminfo "${ROOTFS}/usr/share/terminfo/l/linux"
build_recipe vis "${ROOTFS}/usr/bin/vis"
build_recipe util-linux "${ROOTFS}/usr/sbin/sfdisk"
build_recipe e2fsprogs "${ROOTFS}/usr/sbin/mke2fs"
build_recipe dosfstools "${ROOTFS}/usr/sbin/mkfs.fat"
build_recipe chpasswd "${ROOTFS}/usr/sbin/chpasswd"
build_recipe top "${ROOTFS}/usr/bin/top"
build_recipe diffutils "${ROOTFS}/usr/bin/diff"
build_recipe patch "${ROOTFS}/usr/bin/patch"
build_recipe byacc "${ROOTFS}/usr/bin/yacc"

# POSIX and most portable build systems call the parser generator yacc; keep
# the canonical byacc name working as well.
[ -x "${ROOTFS}/usr/bin/yacc" ] || die "byacc did not install /usr/bin/yacc"
rm -f "${ROOTFS}/usr/bin/byacc"
ln -sf yacc "${ROOTFS}/usr/bin/byacc"

# opendoas needs a yacc on the build host to turn doas's parse.y into C.
if [ ! -x "${ROOTFS}/usr/bin/doas" ]; then
    command -v yacc >/dev/null 2>&1 || command -v bison >/dev/null 2>&1 || \
        die "opendoas needs yacc (bison) on the host to generate parse.c"
fi
build_recipe opendoas "${ROOTFS}/usr/bin/doas"

# Limine ships freestanding BIOS/UEFI stages plus a host tool. The stages are
# copied under /usr/share/limine; packages/limine/build rebuilds the tool with
# musl so miniposix-install can run it from the Live system.
if [ ! -f "${SRC_DIR}/limine-${LIMINE_VERSION}/bin/limine" ]; then
    require_cmd clang ld.lld llvm-ar llvm-objcopy llvm-objdump \
        llvm-readelf nasm mformat mcopy
fi
build_recipe limine "${ROOTFS}/usr/bin/limine"

build_recipe eiwd "${ROOTFS}/usr/bin/iwd"

log "Verifying static linkage of new tools"
for _b in \
    "${ROOTFS}/usr/bin/xz" \
    "${ROOTFS}/usr/bin/zstd" \
    "${ROOTFS}/usr/bin/curl" \
    "${ROOTFS}/usr/bin/git" \
    "${ROOTFS}/usr/bin/stty" \
    "${ROOTFS}/usr/bin/more" \
    "${ROOTFS}/usr/bin/vis" \
    "${ROOTFS}/usr/bin/bsdtar" \
    "${ROOTFS}/usr/sbin/sfdisk" \
    "${ROOTFS}/usr/sbin/fdisk" \
    "${ROOTFS}/usr/sbin/blkid" \
    "${ROOTFS}/usr/sbin/losetup" \
    "${ROOTFS}/usr/bin/mkswap" \
    "${ROOTFS}/usr/sbin/mke2fs" \
    "${ROOTFS}/usr/sbin/mkfs.ext4" \
    "${ROOTFS}/usr/sbin/e2fsck" \
    "${ROOTFS}/usr/sbin/tune2fs" \
    "${ROOTFS}/usr/sbin/dumpe2fs" \
    "${ROOTFS}/usr/sbin/mkfs.fat" \
    "${ROOTFS}/usr/sbin/fsck.fat" \
    "${ROOTFS}/usr/bin/gzip" \
    "${ROOTFS}/usr/bin/top" \
    "${ROOTFS}/usr/bin/diff" \
    "${ROOTFS}/usr/bin/cmp" \
    "${ROOTFS}/usr/bin/diff3" \
    "${ROOTFS}/usr/bin/patch" \
    "${ROOTFS}/usr/bin/yacc" \
    "${ROOTFS}/usr/sbin/chpasswd" \
    "${ROOTFS}/usr/bin/doas"; do
    [ -e "${_b}" ] || die "Missing package output: ${_b}"
    assert_static "${_b}"
done

# FUSE support: the library is the hybrid layer's contract with the kernel,
# fusermount3 is the setuid helper that performs the mount for unprivileged
# users, and both have to be present before the rootfs is populated.
[ -f "${ROOTFS}/usr/lib/libfuse3.a" ] || die "libfuse3.a not installed"
[ -f "${ROOTFS}/usr/include/fuse3/fuse.h" ] || die "fuse3 headers not installed"
[ -f "${ROOTFS}/usr/lib/pkgconfig/fuse3.pc" ] || die "fuse3.pc not installed"
[ -f "${ROOTFS}/etc/fuse.conf" ] || die "fuse3 did not install /etc/fuse.conf"
assert_static "${ROOTFS}/usr/bin/fusermount3"
assert_static "${ROOTFS}/usr/sbin/mount.fuse3"

# limine is a host-built installer tool, but it runs inside the Live system,
# so it must also be statically linked against musl.
[ -x "${ROOTFS}/usr/bin/limine" ] || die "limine not installed"
assert_static "${ROOTFS}/usr/bin/limine"

# vis is the default editor; /usr/bin/vi must resolve to it.
[ -x "${ROOTFS}/usr/bin/vis" ] || die "vis not installed"
[ -e "${ROOTFS}/usr/bin/vi" ] || die "/usr/bin/vi symlink missing"
[ -f "${ROOTFS}/usr/share/terminfo/l/linux" ] || die "linux terminfo entry missing"

# doas is the system's sudo: setuid, policy-protected, and reachable as
# /usr/bin/sudo so that scripts written for sudo keep working.
[ -x "${ROOTFS}/usr/bin/doas" ] || die "doas not installed"
_doas_mode=$(stat -c %a "${ROOTFS}/usr/bin/doas")
[ "${_doas_mode}" = "4755" ] || die "doas mode is ${_doas_mode}, expected 4755"
rm -f "${ROOTFS}/usr/bin/sudo"
ln -sf doas "${ROOTFS}/usr/bin/sudo"
# /etc/doas.conf and the wheel group come from the rootfs overlay, so they are
# checked and mode-fixed by 08-populate-rootfs.sh, not here.

# bsdtar must be reached through both tar names.
for _t in "${ROOTFS}/usr/bin/tar" "${ROOTFS}/bin/tar"; do
    [ -L "${_t}" ] || die "${_t} is not a symlink to bsdtar"
done

log "Extra package build complete"
