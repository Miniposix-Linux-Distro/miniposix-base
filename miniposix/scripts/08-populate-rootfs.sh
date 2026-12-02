#!/bin/sh
# 08-populate-rootfs.sh - populate rootfs overlay, users, fstab, s6 init
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env
require_cmd cp mkdir ln chmod

ensure_dir \
    "${ROOTFS}/etc" "${ROOTFS}/dev" "${ROOTFS}/proc" "${ROOTFS}/sys" \
    "${ROOTFS}/run" "${ROOTFS}/tmp" "${ROOTFS}/var" "${ROOTFS}/home" \
    "${ROOTFS}/root" "${ROOTFS}/usr/bin" "${ROOTFS}/usr/sbin" \
    "${ROOTFS}/sbin" "${ROOTFS}/bin" "${ROOTFS}/var/db/pkg/installed" \
    "${ROOTFS}/var/log" "${ROOTFS}/var/empty"

log "Copying rootfs overlay"
# cp -a preserves mode; overlay contains config and .keep files
cp -a "${ROOT}/rootfs-overlay/." "${ROOTFS}/"

# Ensure permissions
chmod 1777 "${ROOTFS}/tmp"
chmod 0755 "${ROOTFS}/run" "${ROOTFS}/proc" "${ROOTFS}/sys" "${ROOTFS}/dev"

# resolv.conf symlink for DHCP/runtime updates
if [ -e "${ROOTFS}/etc/resolv.conf" ] || [ -L "${ROOTFS}/etc/resolv.conf" ]; then
    rm -f "${ROOTFS}/etc/resolv.conf"
fi
ln -s /run/resolv.conf "${ROOTFS}/etc/resolv.conf"

# Basic required files
[ -f "${ROOTFS}/etc/passwd" ] || cat > "${ROOTFS}/etc/passwd" << 'EOF'
root:x:0:0:root:/root:/bin/sh
EOF
[ -f "${ROOTFS}/etc/group" ] || cat > "${ROOTFS}/etc/group" << 'EOF'
root:x:0:
tty:x:5:
EOF
[ -f "${ROOTFS}/etc/shadow" ] || cat > "${ROOTFS}/etc/shadow" << 'EOF'
root::0:0:99999:7:::
EOF
chmod 0644 "${ROOTFS}/etc/passwd" "${ROOTFS}/etc/group"
chmod 0600 "${ROOTFS}/etc/shadow"

# /sbin/init via s6-linux-init-maker
INITMAKER="${ROOTFS}/usr/bin/s6-linux-init-maker"
S6LI_DIR="${ROOTFS}/etc/s6-linux-init/current"
if [ -x "${INITMAKER}" ]; then
    log "Generating s6-linux-init"
    ensure_dir "${ROOTFS}/etc/s6-linux-init" "${ROOTFS}/sbin"
    # s6-linux-init-maker creates the target directory itself and exits 111
    # if it already exists. Remove the old image, but do not pre-create it.
    clean_dir "${S6LI_DIR}"
    # The binary is statically linked for x86_64 and runs directly on the
    # x86_64 build host; qemu is only a fallback for other hosts.
    _run_initmaker=""
    if [ "$(uname -m 2>/dev/null || true)" != "x86_64" ]; then
        if command -v qemu-x86_64-static >/dev/null 2>&1; then
            _run_initmaker="qemu-x86_64-static"
        elif command -v qemu-x86_64 >/dev/null 2>&1; then
            _run_initmaker="qemu-x86_64"
        fi
    fi
    # -c must be the final location: it is embedded in the generated scripts.
    # -f points at the overlay skeleton (rc.init, rc.shutdown, runlevel).
    # shellcheck disable=SC2086
    if ! ${_run_initmaker} "${INITMAKER}" \
        -1 \
        -G "/usr/bin/getty 38400 tty1" \
        -c /etc/s6-linux-init/current \
        -p /usr/bin:/bin:/usr/sbin:/sbin \
        -m 0022 \
        -f "${ROOT}/rootfs-overlay/etc/s6-linux-init/skel" \
        "${S6LI_DIR}" >"${LOG_DIR}/s6-linux-init-maker.log" 2>&1; then
        tail -n 40 "${LOG_DIR}/s6-linux-init-maker.log" >&2 || true
        die "s6-linux-init-maker failed; see ${LOG_DIR}/s6-linux-init-maker.log"
    fi

    # Kernel executes /sbin/init; point it at the generated stage 1 script.
    rm -f "${ROOTFS}/sbin/init"
    ln -s /etc/s6-linux-init/current/bin/init "${ROOTFS}/sbin/init"
else
    warn "s6-linux-init-maker not found; creating minimal /sbin/init placeholder"
    cat > "${ROOTFS}/sbin/init" << 'EOF'
#!/bin/sh
exec /bin/sh
EOF
    chmod 0755 "${ROOTFS}/sbin/init"
fi

[ -x "${ROOTFS}/sbin/init" ] || [ -L "${ROOTFS}/sbin/init" ] || die "/sbin/init missing"

# Install /usr/bin/pkg
if [ -f "${ROOT}/scripts/pkg" ]; then
    cp "${ROOT}/scripts/pkg" "${ROOTFS}/usr/bin/pkg"
    chmod 0755 "${ROOTFS}/usr/bin/pkg"
elif [ -f "${ROOT}/rootfs-overlay/usr/bin/pkg" ]; then
    chmod 0755 "${ROOTFS}/usr/bin/pkg" || true
fi

# Compile s6-rc service database if s6-rc-compile is present
S6_RC_COMPILE="${ROOTFS}/usr/bin/s6-rc-compile"
if [ -x "${S6_RC_COMPILE}" ] && [ -d "${ROOTFS}/etc/s6-rc" ]; then
    log "Compiling s6-rc database"
    _run_s6rc=""
    if [ "$(uname -m 2>/dev/null || true)" != "x86_64" ]; then
        if command -v qemu-x86_64-static >/dev/null 2>&1; then
            _run_s6rc="qemu-x86_64-static"
        elif command -v qemu-x86_64 >/dev/null 2>&1; then
            _run_s6rc="qemu-x86_64"
        fi
    fi
    rm -rf "${ROOTFS}/etc/s6-rc/compiled"
    # shellcheck disable=SC2086
    if ! ${_run_s6rc} "${S6_RC_COMPILE}" \
        "${ROOTFS}/etc/s6-rc/compiled" "${ROOTFS}/etc/s6-rc" \
        >"${LOG_DIR}/s6-rc-compile.log" 2>&1; then
        tail -n 40 "${LOG_DIR}/s6-rc-compile.log" >&2 || true
        die "s6-rc-compile failed; see ${LOG_DIR}/s6-rc-compile.log"
    fi
fi

log "Rootfs population complete"
