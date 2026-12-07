#!/bin/sh
# lib.sh - common POSIX helper functions for Miniposix build scripts
# shellcheck shell=sh

set -eu

# Do not let the invoking top-level make leak its flags into target builds.
# Without this a bare `make` in a build script can recurse into the project
# Makefile instead of the unpacked upstream sources.
unset MAKEFLAGS MFLAGS MAKELEVEL 2>/dev/null || true

# --- Paths ---
# shellcheck disable=SC2034
: "${ROOT:=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)}"
: "${BUILD_DIR:=${ROOT}/build}"
: "${SRC_DIR:=${BUILD_DIR}/src}"
: "${LOG_DIR:=${BUILD_DIR}/logs}"
: "${ROOTFS:=${BUILD_DIR}/rootfs}"
: "${BOOT_DIR:=${BUILD_DIR}/boot}"
: "${ISO_DIR:=${BUILD_DIR}/iso}"
: "${TOOLCHAIN_DIR:=${BUILD_DIR}/toolchain}"
: "${OS_NAME:=Miniposix}"
: "${OS_ID:=miniposix-base}"
: "${OS_VERSION:=W26}"
: "${OS_EDITION:=base}"

# --- Logging ---
_ts() {
    date -u '+%Y-%m-%dT%H:%M:%SZ'
}

log() {
    printf '[%s] [INFO] %s\n' "$(_ts)" "$*" >&2
}

warn() {
    printf '[%s] [WARN] %s\n' "$(_ts)" "$*" >&2
}

die() {
    printf '[%s] [ERROR] %s\n' "$(_ts)" "$*" >&2
    exit 1
}

# Run a command, tee output to a timestamped log file.
# Usage: run_log <name> cmd [args...]
run_log() {
    _name=$1
    shift
    mkdir -p "${LOG_DIR}"
    _logfile="${LOG_DIR}/$(date -u '+%Y%m%dT%H%M%SZ')-${_name}.log"
    log "Running: $* (log: ${_logfile})"
    if "$@" >"${_logfile}" 2>&1; then
        log "OK: ${_name}"
    else
        _rc=$?
        warn "FAILED: ${_name} (rc=${_rc}); see ${_logfile}"
        tail -n 40 "${_logfile}" >&2 || true
        return "${_rc}"
    fi
}

# --- Prerequisites ---
require_cmd() {
    _missing=0
    for _c in "$@"; do
        if ! command -v "${_c}" >/dev/null 2>&1; then
            warn "Missing required command: ${_c}"
            _missing=1
        fi
    done
    [ "${_missing}" -eq 0 ] || die "Install missing host dependencies and retry"
}

# --- Filesystem helpers ---
ensure_dir() {
    for _d in "$@"; do
        mkdir -p "${_d}"
    done
}

# --- Fetch & verify ---
# fetch <url> <dest_file>
fetch() {
    _url=$1
    _dest=$2
    if [ -f "${_dest}" ]; then
        log "Already present: ${_dest}"
        return 0
    fi
    ensure_dir "$(dirname "${_dest}")"
    _tmp="${_dest}.tmp.$$"
    log "Downloading: ${_url}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "${_tmp}" "${_url}" || { rm -f "${_tmp}"; die "curl failed: ${_url}"; }
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "${_tmp}" "${_url}" || { rm -f "${_tmp}"; die "wget failed: ${_url}"; }
    else
        die "Neither curl nor wget found"
    fi
    mv "${_tmp}" "${_dest}"
}

# verify_sha256 <file> <expected_sha256>
verify_sha256() {
    _file=$1
    _expected=$2
    [ -f "${_file}" ] || die "Cannot verify missing file: ${_file}"
    _actual=$(sha256sum "${_file}" | awk '{print $1}')
    if [ "${_actual}" != "${_expected}" ]; then
        die "SHA256 mismatch for ${_file}: expected ${_expected}, got ${_actual}"
    fi
    log "SHA256 OK: ${_file}"
}

# fetch_verify <url> <dest> <sha256>
fetch_verify() {
    fetch "$1" "$2"
    verify_sha256 "$2" "$3"
}

# --- Extraction ---
# extract_tar <archive> <dest_dir>
extract_tar() {
    _archive=$1
    _dest=$2
    ensure_dir "${_dest}"
    case "${_archive}" in
        *.tar.gz|*.tgz)   tar -xzf "${_archive}" -C "${_dest}" ;;
        *.tar.xz)         tar -xJf "${_archive}" -C "${_dest}" ;;
        *.tar.bz2)        tar -xjf "${_archive}" -C "${_dest}" ;;
        *.tar)            tar -xf "${_archive}" -C "${_dest}" ;;
        *)                die "Unsupported archive format: ${_archive}" ;;
    esac
}

# --- Git helpers ---
# git_clone_pin <url> <dest_dir> <commit>
git_clone_pin() {
    _url=$1
    _dest=$2
    _commit=$3
    if [ -d "${_dest}/.git" ]; then
        log "Git repo exists: ${_dest}"
        (
            cd "${_dest}"
            git remote set-url origin "${_url}" >/dev/null 2>&1 || true
            git fetch --depth 1 origin "${_commit}" >/dev/null 2>&1 || git fetch origin "${_commit}" >/dev/null 2>&1 || git fetch origin >/dev/null 2>&1 || true
            git checkout -q "${_commit}" 2>/dev/null || git checkout -q FETCH_HEAD
        ) || die "Failed to checkout ${_commit} in ${_dest}"
        return 0
    fi
    ensure_dir "$(dirname "${_dest}")"
    log "Cloning ${_url} -> ${_dest}"
    git init -q "${_dest}"
    (
        cd "${_dest}"
        git remote add origin "${_url}"
        if git fetch --depth 1 origin "${_commit}" >/dev/null 2>&1; then
            git checkout -q FETCH_HEAD
        else
            git fetch origin >/dev/null 2>&1
            git checkout -q "${_commit}"
        fi
    ) || die "Failed to clone/pin ${_url} at ${_commit}"
}

# --- Patching ---
# apply_patches <src_dir> <patch_dir>
apply_patches() {
    _src=$1
    _pdir=$2
    [ -d "${_pdir}" ] || return 0
    for _p in "${_pdir}"/*.patch; do
        [ -f "${_p}" ] || continue
        _marker="${_src}/.applied-$(basename "${_p}")"
        if [ -f "${_marker}" ]; then
            log "Patch already applied: $(basename "${_p}")"
            continue
        fi
        log "Applying patch: $(basename "${_p}")"
        (cd "${_src}" && patch -p1 < "${_p}")
        : > "${_marker}"
    done
}

# --- Build env ---
setup_cross_env() {
    : "${TARGET:=x86_64-linux-musl}"
    : "${CROSS_COMPILE:=${TARGET}-}"
    PATH="${TOOLCHAIN_DIR}/bin:${PATH}"
    export PATH CROSS_COMPILE TARGET
    export CC="${CROSS_COMPILE}gcc"
    export AR="${CROSS_COMPILE}ar"
    export RANLIB="${CROSS_COMPILE}ranlib"
    export STRIP="${CROSS_COMPILE}strip"
    export LD="${CROSS_COMPILE}ld"
}

# --- Checks ---
assert_static() {
    _bin=$1
    [ -f "${_bin}" ] || die "Binary not found: ${_bin}"
    if file -L "${_bin}" | grep -q 'statically linked'; then
        log "Static OK: ${_bin}"
        return 0
    fi
    die "Not statically linked: ${_bin}"
}

# --- Cleanup helper ---
clean_dir() {
    _d=$1
    if [ -d "${_d}" ]; then
        rm -rf "${_d}"
    fi
}
