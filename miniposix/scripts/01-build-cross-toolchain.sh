#!/bin/sh
# 01-build-cross-toolchain.sh - build x86_64-linux-musl cross toolchain
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

: "${MUSL_CROSS_MAKE_REPO:=https://github.com/richfelker/musl-cross-make.git}"
: "${MUSL_CROSS_MAKE_COMMIT:=5e8042e63de29f8473fc3b0b831a587ba284e1a8}"
: "${TARGET:=x86_64-linux-musl}"
: "${MUSL_VERSION:=1.2.6}"

MCM_DIR="${SRC_DIR}/musl-cross-make"
MARKER="${TOOLCHAIN_DIR}/.built-${TARGET}"

if [ -f "${MARKER}" ]; then
    log "Cross toolchain already built: ${MARKER}"
    exit 0
fi

require_cmd git make gcc g++ awk sed patch tar xz

log "Fetching musl-cross-make"
git_clone_pin "${MUSL_CROSS_MAKE_REPO}" "${MCM_DIR}" "${MUSL_CROSS_MAKE_COMMIT}"

log "Installing musl-cross-make config"
cp "${ROOT}/config/musl/config.mak" "${MCM_DIR}/config.mak"
# Ensure output goes to our toolchain dir
if grep -q '^OUTPUT' "${MCM_DIR}/config.mak"; then
    # replace existing OUTPUT
    tmp="${MCM_DIR}/config.mak.tmp"
    sed "s|^OUTPUT.*|OUTPUT = ${TOOLCHAIN_DIR}|" "${MCM_DIR}/config.mak" > "${tmp}"
    mv "${tmp}" "${MCM_DIR}/config.mak"
else
    printf 'OUTPUT = %s\n' "${TOOLCHAIN_DIR}" >> "${MCM_DIR}/config.mak"
fi

# musl-cross-make applies patches from patches/<source> while it extracts
# each source tree. Install our musl patches so the toolchain libc matches
# the libc that 03-build-libc.sh installs into the target rootfs.
MUSL_PATCH_SRC="${ROOT}/patches/musl"
if [ -d "${MUSL_PATCH_SRC}" ]; then
    log "Installing musl patches for musl-cross-make"
    ensure_dir "${MCM_DIR}/patches/musl-${MUSL_VERSION}"
    for _p in "${MUSL_PATCH_SRC}"/*.patch; do
        [ -f "${_p}" ] || continue
        cp "${_p}" "${MCM_DIR}/patches/musl-${MUSL_VERSION}/"
    done
fi

log "Building cross toolchain (this may take a while)"
(
    cd "${MCM_DIR}"
    run_log toolchain-make make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)" TARGET="${TARGET}"
    run_log toolchain-install make install TARGET="${TARGET}" OUTPUT="${TOOLCHAIN_DIR}"
)

# musl-cross-make install sometimes places into OUTPUT/<target> or OUTPUT directly;
# normalize by ensuring bin/ has compiler.
if [ ! -x "${TOOLCHAIN_DIR}/bin/${TARGET}-gcc" ]; then
    # try common nested layout
    if [ -x "${TOOLCHAIN_DIR}/${TARGET}/bin/${TARGET}-gcc" ]; then
        log "Normalizing nested toolchain layout"
        for _f in "${TOOLCHAIN_DIR}/${TARGET}"/bin/*; do
            [ -e "${_f}" ] || continue
            ln -sf "../${TARGET}/bin/$(basename "${_f}")" "${TOOLCHAIN_DIR}/bin/$(basename "${_f}")"
        done
    fi
fi

[ -x "${TOOLCHAIN_DIR}/bin/${TARGET}-gcc" ] || die "Toolchain compiler not found: ${TOOLCHAIN_DIR}/bin/${TARGET}-gcc"

log "Verifying cross compiler"
PATH="${TOOLCHAIN_DIR}/bin:${PATH}"
export PATH
"${TARGET}-gcc" --version >/dev/null 2>&1 || die "${TARGET}-gcc failed"

TMPDIR_TEST="${BUILD_DIR}/tmp/toolchain-test"
ensure_dir "${TMPDIR_TEST}"
cat > "${TMPDIR_TEST}/hello.c" << 'C'
#include <stdio.h>
int main(void) { puts("ok"); return 0; }
C
"${TARGET}-gcc" -static -o "${TMPDIR_TEST}/hello" "${TMPDIR_TEST}/hello.c"
file "${TMPDIR_TEST}/hello" | grep -q 'statically linked' || die "Test binary is not statically linked"
# Run via qemu-user if available, otherwise just check linkage
if command -v qemu-x86_64-static >/dev/null 2>&1; then
    _out=$(qemu-x86_64-static "${TMPDIR_TEST}/hello")
    [ "${_out}" = "ok" ] || die "Test binary output mismatch: ${_out}"
elif command -v qemu-x86_64 >/dev/null 2>&1; then
    _out=$(qemu-x86_64 "${TMPDIR_TEST}/hello")
    [ "${_out}" = "ok" ] || die "Test binary output mismatch: ${_out}"
else
    log "qemu-x86_64 not found; skipping runtime test, static link verified"
fi

: > "${MARKER}"
log "Cross toolchain ready: ${TOOLCHAIN_DIR}"
