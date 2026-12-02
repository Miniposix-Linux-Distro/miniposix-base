#!/bin/sh
# posix-tests.sh - build and run Open POSIX Test Suite (host-assisted)
# Requires: cross toolchain, POSIX test suite sources, and a running target/QEMU env.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "${SCRIPT_DIR}/.." && pwd)
# shellcheck source=scripts/lib.sh
. "${ROOT}/scripts/lib.sh"

: "${POSIX_TEST_URL:=https://downloads.sourceforge.net/project/posixtest/posixtest/posixtest-1.5.2/posixtest-1.5.2.tar.gz}"
: "${POSIX_TEST_SHA256:=}" # fill with verified sha256 before use
: "${POSIX_TEST_TAR:=${SRC_DIR}/posixtest.tar.gz}"
: "${POSIX_TEST_DIR:=${BUILD_DIR}/work/posixtest}"

log "POSIX test harness placeholder"
log "Set POSIX_TEST_SHA256 and implement target execution strategy (QEMU/ssh/serial)."
[ -n "${POSIX_TEST_SHA256}" ] || die "POSIX_TEST_SHA256 not set; refusing to download unverified test suite"

fetch_verify "${POSIX_TEST_URL}" "${POSIX_TEST_TAR}" "${POSIX_TEST_SHA256}"
clean_dir "${POSIX_TEST_DIR}"
ensure_dir "${POSIX_TEST_DIR}"
extract_tar "${POSIX_TEST_TAR}" "${POSIX_TEST_DIR}"

log "Build/run steps depend on selected POSIX suite; integrate after rootfs boots."
