#!/bin/sh
# 00-prepare-host.sh - verify host tools and create build directories
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

log "Checking host dependencies"
require_cmd sh awk sed grep find patch tar xz gzip cpio git sha256sum file make cc \
    meson ninja
# Optional but recommended; warn only for some
for _c in curl wget xorriso bison flex bc perl; do
    if ! command -v "${_c}" >/dev/null 2>&1; then
        warn "Optional/recommended host command not found: ${_c}"
    fi
done
if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    die "Need curl or wget for source downloads"
fi

log "Creating build directories"
ensure_dir \
    "${BUILD_DIR}" \
    "${SRC_DIR}" \
    "${LOG_DIR}" \
    "${ROOTFS}" \
    "${BOOT_DIR}" \
    "${ISO_DIR}/boot/limine" \
    "${ISO_DIR}/EFI/BOOT"

log "Host preparation complete"
