#!/bin/sh
# 12-build-edition.sh - build a derived Miniposix edition on top of miniposix-base
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

EDITION=${1:-${EDITION:-}}
[ -n "${EDITION}" ] || die "usage: 12-build-edition.sh <console|ice|path>"

case "${EDITION}" in
    */*) EDITION_DIR=${EDITION} ;;
    *) EDITION_DIR=${ROOT}/editions/${EDITION}-edition ;;
esac
[ -d "${EDITION_DIR}" ] || die "edition not found: ${EDITION_DIR}"

CONF="${EDITION_DIR}/edition.conf"
[ -f "${CONF}" ] || die "missing edition config: ${CONF}"

# shellcheck disable=SC1090
. "${CONF}"

: "${EDITION_NAME:?EDITION_NAME required}"
: "${EDITION_CODENAME:?EDITION_CODENAME required}"
: "${EDITION_VERSION:?EDITION_VERSION required}"
: "${EDITION_ID:=miniposix-${EDITION_CODENAME}-edition}"
: "${EDITION_PRETTY_NAME:=Miniposix ${EDITION_NAME} ${EDITION_VERSION}}"
: "${EDITION_ISO_NAME:=miniposix-${EDITION_CODENAME}-edition-${EDITION_VERSION}-x86_64.iso}"
: "${EDITION_ISO_LABEL:=MINIPOSIX}"
: "${EDITION_PACKAGES:=}"

BASE_ROOTFS="${ROOTFS}"
[ -d "${BASE_ROOTFS}" ] || die "base rootfs missing: ${BASE_ROOTFS} (run make rootfs first)"

EDIT_BUILD_DIR="${BUILD_DIR}/editions/${EDITION_CODENAME}"
EDIT_ROOTFS="${EDIT_BUILD_DIR}/rootfs"
EDIT_ISO_DIR="${EDIT_BUILD_DIR}/iso"
EDIT_BOOT_DIR="${EDIT_BUILD_DIR}/boot"
EDIT_LOG_DIR="${EDIT_BUILD_DIR}/logs"
EDIT_SRC_DIR="${BUILD_DIR}/src"
mkdir -p "${EDIT_BUILD_DIR}" "${EDIT_LOG_DIR}" "${EDIT_SRC_DIR}" "${EDIT_BOOT_DIR}"

log "Building edition ${EDITION_NAME} (${EDITION_CODENAME} ${EDITION_VERSION})"
rm -rf "${EDIT_ROOTFS}" "${EDIT_ISO_DIR}"
cp -a "${BASE_ROOTFS}" "${EDIT_ROOTFS}"
cp -a "${BOOT_DIR}/." "${EDIT_BOOT_DIR}/" 2>/dev/null || true

# Use cross toolchain for static target builds when available.
if [ -x "${TOOLCHAIN_DIR}/bin/${TARGET:-x86_64-linux-musl}-gcc" ]; then
    setup_cross_env
fi

# Apply edition overlay if present.
if [ -d "${EDITION_DIR}/rootfs-overlay" ]; then
    log "Applying overlay ${EDITION_DIR}/rootfs-overlay"
    cp -a "${EDITION_DIR}/rootfs-overlay/." "${EDIT_ROOTFS}/"
fi

# Build and install edition-specific packages.
for _pkg in ${EDITION_PACKAGES}; do
    _pkg_dir=""
    if [ -d "${EDITION_DIR}/packages/${_pkg}" ]; then
        _pkg_dir="${EDITION_DIR}/packages/${_pkg}"
    elif [ -d "${ROOT}/packages/${_pkg}" ]; then
        _pkg_dir="${ROOT}/packages/${_pkg}"
    else
        die "edition package not found: ${_pkg}"
    fi

    _marker="${EDIT_ROOTFS}/var/db/pkg/installed/${_pkg}/.edition-built"
    if [ -f "${_marker}" ]; then
        log "${_pkg} already installed in edition rootfs"
        continue
    fi

    log "Building edition package ${_pkg}"
    (
        cd "${EDIT_SRC_DIR}"
        DESTDIR="${EDIT_ROOTFS}" PKG_NAME="${_pkg}" PKG_DIR="${_pkg_dir}" \
        ROOT="${ROOT}" BUILD_DIR="${BUILD_DIR}" SRC_DIR="${EDIT_SRC_DIR}" \
        LOG_DIR="${EDIT_LOG_DIR}" ROOTFS="${EDIT_ROOTFS}" \
        sh "${_pkg_dir}/build"
    )

    mkdir -p "${EDIT_ROOTFS}/var/db/pkg/installed/${_pkg}"
    if [ -f "${_pkg_dir}/version" ]; then
        head -n 1 "${_pkg_dir}/version" > "${EDIT_ROOTFS}/var/db/pkg/installed/${_pkg}/version"
    else
        printf 'edition\n' > "${EDIT_ROOTFS}/var/db/pkg/installed/${_pkg}/version"
    fi
    : > "${_marker}"
done

# Update OS identity.
cat > "${EDIT_ROOTFS}/etc/os-release" <<EOF
NAME="Miniposix ${EDITION_NAME}"
PRETTY_NAME="${EDITION_PRETTY_NAME}"
ID=${EDITION_ID}
ID_LIKE=miniposix-base
VERSION_ID="${EDITION_VERSION}"
VERSION="${EDITION_VERSION}"
VERSION_CODENAME="${EDITION_CODENAME}"
EDITION="${EDITION_CODENAME}"
BASE_ID="miniposix-base"
BASE_VERSION="W26"
HOME_URL="https://github.com/Miniposix-Linux-Distro"
EOF
chmod 0644 "${EDIT_ROOTFS}/etc/os-release"

printf '%s\n' "${EDITION_ID}" > "${EDIT_ROOTFS}/etc/hostname"

log "Creating ISO ${EDITION_ISO_NAME}"
(
    export ROOT
    export BUILD_DIR
    export SRC_DIR="${BUILD_DIR}/src"
    export LOG_DIR="${EDIT_LOG_DIR}"
    export ROOTFS="${EDIT_ROOTFS}"
    export BOOT_DIR="${EDIT_BOOT_DIR}"
    export ISO_DIR="${EDIT_ISO_DIR}"
    export ISO_NAME="${EDITION_ISO_NAME}"
    export ISO_LABEL="${EDITION_ISO_LABEL}"
    export LIMINE_ENTRY_NAME="Miniposix ${EDITION_NAME} ${EDITION_VERSION}"
    export OS_NAME="Miniposix ${EDITION_NAME}"
    export OS_ID="${EDITION_ID}"
    export OS_VERSION="${EDITION_VERSION}"
    export OS_EDITION="${EDITION_CODENAME}"
    sh "${SCRIPT_DIR}/09-create-image.sh"
)

log "Edition image ready: ${BUILD_DIR}/${EDITION_ISO_NAME}"
