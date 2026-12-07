#!/bin/sh
# 08-populate-rootfs.sh - populate rootfs overlay, users, fstab, s6 init
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env
require_cmd cp mkdir ln chmod rm mv sha256sum

: "${CACERT_URL:=https://curl.se/ca/cacert.pem}"

ensure_dir \
    "${ROOTFS}/etc" "${ROOTFS}/dev" "${ROOTFS}/proc" "${ROOTFS}/sys" \
    "${ROOTFS}/run" "${ROOTFS}/tmp" "${ROOTFS}/var" "${ROOTFS}/home" \
    "${ROOTFS}/root" "${ROOTFS}/usr/bin" "${ROOTFS}/usr/sbin" \
    "${ROOTFS}/sbin" "${ROOTFS}/bin" "${ROOTFS}/var/db/pkg/installed" \
    "${ROOTFS}/var/log" "${ROOTFS}/var/empty" "${ROOTFS}/boot"

log "Copying rootfs overlay"
# cp -a preserves mode; overlay contains config and .keep files
cp -a "${ROOT}/rootfs-overlay/." "${ROOTFS}/"

# The default s6-rc bundle used to live in a directory named "bundle-default".
# s6-rc-compile does not strip that prefix, so it produced a bundle called
# "bundle-default" and "runlevel default" failed with "default is not a
# recognized identifier", leaving the system without getty. Drop the stale
# directory from persistent rootfs trees; the bundle is now etc/s6-rc/default.
if [ -d "${ROOTFS}/etc/s6-rc/bundle-default" ]; then
    rm -rf "${ROOTFS}/etc/s6-rc/bundle-default"
fi

# The installed system needs the kernel on its own root filesystem. Limine
# also reads it from the ESP created by miniposix-install.
if [ -f "${BOOT_DIR}/vmlinuz" ]; then
    cp "${BOOT_DIR}/vmlinuz" "${ROOTFS}/boot/vmlinuz"
    chmod 0644 "${ROOTFS}/boot/vmlinuz"
else
    warn "Kernel not found at ${BOOT_DIR}/vmlinuz; /boot/vmlinuz not installed"
fi

# --- Graphical boot splash -------------------------------------------------
# The splash logo is converted into a C header so /sbin/fbsplash has no
# runtime file dependencies beyond the kernel framebuffer. SPLASH_LOGO can
# point at any PNG/JPEG/SVG file; the repository copy is used by default.
SPLASH_SRC="${ROOT}/tools/fbsplash/fbsplash.c"
SPLASH_LOGO="${SPLASH_LOGO:-${ROOT}/assets/logo.png}"
SPLASH_BUILD="${BUILD_DIR}/splash"
if [ -f "${SPLASH_SRC}" ]; then
    [ -f "${SPLASH_LOGO}" ] || die "Splash logo not found: ${SPLASH_LOGO}"
    require_cmd python3
    ensure_dir "${SPLASH_BUILD}" "${ROOTFS}/sbin"
    log "Converting splash logo: ${SPLASH_LOGO}"
    python3 "${ROOT}/tools/fbsplash/mksplash-logo.py" \
        "${SPLASH_LOGO}" "${SPLASH_BUILD}/splash_logo.h" 200
    log "Building /sbin/fbsplash"
    "${CC:-${CROSS_COMPILE}gcc}" -static -Os -std=c99 -Wall -Wextra \
        -I"${SPLASH_BUILD}" \
        -o "${ROOTFS}/sbin/fbsplash" "${SPLASH_SRC}"
    chmod 0755 "${ROOTFS}/sbin/fbsplash"
    assert_static "${ROOTFS}/sbin/fbsplash"
else
    warn "Missing ${SPLASH_SRC}; graphical boot splash disabled"
fi

# Ensure permissions
chmod 1777 "${ROOTFS}/tmp"
chmod 0755 "${ROOTFS}/run" "${ROOTFS}/proc" "${ROOTFS}/sys" "${ROOTFS}/dev"

# Setuid helpers. doas authenticates as root and then drops privileges, and
# passwd/su need to rewrite /etc/shadow, so all three must keep mode 4755
# through the cpio archive (09 verifies that) and through the disk install.
for _suid in usr/bin/doas usr/bin/passwd usr/bin/su usr/bin/fusermount3; do
    [ -e "${ROOTFS}/${_suid}" ] || die "setuid helper missing: /${_suid}"
    chmod 4755 "${ROOTFS}/${_suid}"
done

# doas refuses to run when its policy is writable by anyone else.
[ -f "${ROOTFS}/etc/doas.conf" ] || die "missing /etc/doas.conf"
chmod 0600 "${ROOTFS}/etc/doas.conf"

# The wheel group gates doas. It ships in the overlay; recreate it when an
# older rootfs tree is reused so useradd -G wheel keeps working.
if ! awk -F: '$1 == "wheel" { found = 1 } END { exit !found }' "${ROOTFS}/etc/group"; then
    printf 'wheel:x:10:\n' >> "${ROOTFS}/etc/group"
fi

# bsdtar is the system tar; keep both entry points in sync in case an older
# rootfs still carries the sbase tar.
if [ -x "${ROOTFS}/usr/bin/bsdtar" ]; then
    rm -f "${ROOTFS}/usr/bin/tar"
    ln -sf bsdtar "${ROOTFS}/usr/bin/tar"
    rm -f "${ROOTFS}/bin/tar"
    ln -sf ../usr/bin/bsdtar "${ROOTFS}/bin/tar"
fi

# CA certificates. The bundle is refreshed regularly, so verify it against the
# hash published next to it instead of pinning a hash that would go stale.
_cacert="${SRC_DIR}/cacert.pem"
_cacert_sha="${SRC_DIR}/cacert.pem.sha256"
_cacert_ok=0
if [ -f "${_cacert}" ] && [ -f "${_cacert_sha}" ]; then
    _expected=$(awk 'NR == 1 { print $1 }' "${_cacert_sha}")
    _actual=$(sha256sum "${_cacert}" | awk '{ print $1 }')
    if [ -n "${_expected}" ] && [ "${_actual}" = "${_expected}" ]; then
        _cacert_ok=1
    fi
fi
if [ "${_cacert_ok}" -eq 0 ]; then
    log "Fetching CA certificate bundle"
    rm -f "${_cacert}" "${_cacert_sha}"
    fetch "${CACERT_URL}" "${_cacert}"
    fetch "${CACERT_URL}.sha256" "${_cacert_sha}"
fi
_expected=$(awk 'NR == 1 { print $1 }' "${_cacert_sha}")
[ -n "${_expected}" ] || die "CA certificate hash file is empty"
verify_sha256 "${_cacert}" "${_expected}"
ensure_dir "${ROOTFS}/etc/ssl/certs"
cp "${_cacert}" "${ROOTFS}/etc/ssl/cert.pem"
chmod 0644 "${ROOTFS}/etc/ssl/cert.pem"
ln -sfn ../cert.pem "${ROOTFS}/etc/ssl/certs/ca-certificates.crt"

# resolv.conf symlink for DHCP/runtime updates
if [ -e "${ROOTFS}/etc/resolv.conf" ] || [ -L "${ROOTFS}/etc/resolv.conf" ]; then
    rm -f "${ROOTFS}/etc/resolv.conf"
fi
ln -s /run/resolv.conf "${ROOTFS}/etc/resolv.conf"

# The mount table is provided by the kernel. fusermount3 reads /etc/mtab (and
# refuses to unmount a FUSE filesystem when it is missing), and it detects the
# /proc symlink and skips rewriting it. util-linux mount would create this
# symlink as well; the target has no such tool in the base image.
if [ -e "${ROOTFS}/etc/mtab" ] || [ -L "${ROOTFS}/etc/mtab" ]; then
    rm -f "${ROOTFS}/etc/mtab"
fi
ln -s ../proc/self/mounts "${ROOTFS}/etc/mtab"

# /var/run is conventionally a symlink to the tmpfs at /run.  login(1)
# writes utmp there and warns when the path is missing.
if [ -e "${ROOTFS}/var/run" ] || [ -L "${ROOTFS}/var/run" ]; then
    rm -rf "${ROOTFS}/var/run"
fi
ln -s /run "${ROOTFS}/var/run"

# Basic required files
[ -f "${ROOTFS}/etc/passwd" ] || cat > "${ROOTFS}/etc/passwd" << 'EOF'
root::0:0:root:/root:/bin/sh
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

# OS identity. Keep overlay-provided metadata when present; otherwise emit a
# default miniposix-base identity.
if [ ! -f "${ROOTFS}/etc/os-release" ]; then
    cat > "${ROOTFS}/etc/os-release" << 'EOF'
NAME="Miniposix Base"
PRETTY_NAME="Miniposix Base W26"
ID=miniposix-base
ID_LIKE=miniposix
VERSION_ID="W26"
VERSION="W26"
VERSION_CODENAME="base"
EDITION="base"
HOME_URL="https://github.com/Miniposix-Linux-Distro"
EOF
fi
chmod 0644 "${ROOTFS}/etc/os-release"

# /sbin/init via s6-linux-init-maker.
# The maker only ever does mkdir(target): it returns 111 on EEXIST and may
# leave a half-written target after a crash. Generate into a staging path
# first, then swap it into place so reruns are always clean and idempotent.
INITMAKER="${ROOTFS}/usr/bin/s6-linux-init-maker"
S6LI_DIR="${ROOTFS}/etc/s6-linux-init/current"
S6LI_STAGE="${ROOTFS}/etc/s6-linux-init/.current.new"
S6LI_SKEL="${ROOT}/rootfs-overlay/etc/s6-linux-init/skel"
if [ -x "${INITMAKER}" ]; then
    log "Generating s6-linux-init"
    ensure_dir "${ROOTFS}/etc/s6-linux-init" "${ROOTFS}/sbin"

    # These four files are mandatory for s6-linux-init-maker -f.
    for _f in rc.init rc.shutdown rc.shutdown.final runlevel; do
        [ -f "${S6LI_SKEL}/${_f}" ] || \
            die "Missing s6-linux-init skeleton file: ${S6LI_SKEL}/${_f}"
    done

    clean_dir "${S6LI_STAGE}"
    # The binary is statically linked for x86_64 and runs directly on the
    # x86_64 build host; qemu is only a fallback for other hosts.
    _run_initmaker=""
    if [ "$(uname -m 2>/dev/null || true)" != "x86_64" ]; then
        if command -v qemu-x86_64-static >/dev/null 2>&1; then
            _run_initmaker="qemu-x86_64-static"
        elif command -v qemu-x86_64 >/dev/null 2>&1; then
            _run_initmaker="qemu-x86_64"
        else
            die "Cannot execute x86_64 s6-linux-init-maker on this host"
        fi
    fi
    # -c must be the final runtime location: it is embedded in the generated
    # scripts. -f points at the overlay skeleton (rc.init, rc.shutdown,
    # rc.shutdown.final, runlevel). The last argument is the (empty) staging
    # directory that the maker creates itself.
    # shellcheck disable=SC2086
    # Note: do not pass -d here. The generated /init mounts devtmpfs on /dev
    # already; s6-linux-init -d would try to mount devtmpfs a second time and
    # fails with a fatal 111. ubase getty takes a device path, not tty/baud.
    # The getty services are started by the default s6-rc bundle, not by the
    # early-getty helper: two gettys on tty1 would fight over the console.
    # -V 0 keeps s6-linux-init quiet. Its version banner is written to the
    # console it inherits (the serial console here), never to /dev/fb0, so it
    # cannot overwrite the graphical splash.
    if ! ${_run_initmaker} "${INITMAKER}" \
        -1 \
        -V 0 \
        -c /etc/s6-linux-init/current \
        -p /usr/bin:/bin:/usr/sbin:/sbin \
        -m 0022 \
        -f "${S6LI_SKEL}" \
        "${S6LI_STAGE}" >"${LOG_DIR}/s6-linux-init-maker.log" 2>&1; then
        tail -n 40 "${LOG_DIR}/s6-linux-init-maker.log" >&2 || true
        die "s6-linux-init-maker failed; see ${LOG_DIR}/s6-linux-init-maker.log"
    fi
    [ -x "${S6LI_STAGE}/bin/init" ] || die "s6-linux-init-maker produced no bin/init"

    # Replace the previous image only after a complete new image exists.
    clean_dir "${S6LI_DIR}"
    mv "${S6LI_STAGE}" "${S6LI_DIR}"

    # Kernel executes /sbin/init; point it at the generated stage 1 script.
    rm -f "${ROOTFS}/sbin/init"
    ln -s /etc/s6-linux-init/current/bin/init "${ROOTFS}/sbin/init"
else
    warn "s6-linux-init-maker not found; creating minimal /sbin/init placeholder"
    rm -f "${ROOTFS}/sbin/init"
    cat > "${ROOTFS}/sbin/init" << 'EOF'
#!/bin/sh
exec /bin/sh
EOF
    chmod 0755 "${ROOTFS}/sbin/init"
fi

[ -x "${ROOTFS}/sbin/init" ] || [ -L "${ROOTFS}/sbin/init" ] || die "/sbin/init missing"

# The kernel only uses an unpacked initramfs directly when /init exists.
# Without it, the kernel falls through to prepare_namespace() and panics with
# "VFS: Unable to mount root fs" even though /sbin/init is present.
# /dev is still the empty ramfs directory here, so create the console nodes to
# get a usable stdio, mount devtmpfs, and hand over to s6-linux-init. The
# generated stage 1 does not pass -d, so it will not try to remount /dev.
rm -f "${ROOTFS}/init"
cat > "${ROOTFS}/init" << 'EOF'
#!/bin/sh
mkdir -p /dev /proc /sys /run /tmp
[ -e /dev/console ] || /usr/bin/mknod /dev/console c 5 1
[ -e /dev/null ] || /usr/bin/mknod /dev/null c 1 3
/usr/bin/mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
/usr/bin/mount -t proc proc /proc 2>/dev/null || true
/usr/bin/mount -t sysfs sysfs /sys 2>/dev/null || true

# The FIFO itself lives on devtmpfs, which s6-linux-init does not remount.
# /run/splash.fifo is a symlink to it; rc.init recreates that symlink after
# s6-linux-init installs the final tmpfs on /run. This lets the splash daemon
# keep its open descriptor across the /run remount.
if [ -x /sbin/fbsplash ]; then
    [ -p /dev/splash.fifo ] || /usr/bin/mkfifo -m 0600 /dev/splash.fifo 2>/dev/null || true
    /usr/bin/ln -sf /dev/splash.fifo /run/splash.fifo 2>/dev/null || true
    # Tell rc.init that /init has already handled the splash, even if the
    # daemon exits because there is no framebuffer (serial-only boot).
    : > /dev/splash.init 2>/dev/null || true
    /sbin/fbsplash </dev/null >/dev/null 2>&1 &
fi

exec /sbin/init </dev/console >/dev/console 2>&1
EOF
chmod 0755 "${ROOTFS}/init"

# ubase getty hardcodes /bin/login but userland installs login under /usr/bin.
if [ -x "${ROOTFS}/usr/bin/login" ] && [ ! -e "${ROOTFS}/bin/login" ]; then
    ln -s ../usr/bin/login "${ROOTFS}/bin/login"
fi

# Install /usr/bin/pkg
if [ -f "${ROOT}/scripts/pkg" ]; then
    cp "${ROOT}/scripts/pkg" "${ROOTFS}/usr/bin/pkg"
    chmod 0755 "${ROOTFS}/usr/bin/pkg"
elif [ -f "${ROOT}/rootfs-overlay/usr/bin/pkg" ]; then
    chmod 0755 "${ROOTFS}/usr/bin/pkg" || true
fi

# Compile s6-rc service database if s6-rc-compile is present.
# s6-rc-compile refuses to overwrite its output, and the output directory
# lives inside the source directory, so it must not be present while the
# source tree is scanned. Move any old database aside, compile into a staging
# directory outside the source tree, then swap the result in.
S6_RC_COMPILE="${ROOTFS}/usr/bin/s6-rc-compile"
S6_RC_SRC="${ROOTFS}/etc/s6-rc"
S6_RC_DB="${S6_RC_SRC}/compiled"
S6_RC_STAGE="${BUILD_DIR}/work/s6-rc-compiled.new"
S6_RC_OLD="${BUILD_DIR}/work/s6-rc-compiled.old"
if [ -x "${S6_RC_COMPILE}" ] && [ -d "${S6_RC_SRC}" ]; then
    log "Compiling s6-rc database"
    ensure_dir "${BUILD_DIR}/work"
    clean_dir "${S6_RC_STAGE}"
    clean_dir "${S6_RC_OLD}"
    if [ -d "${S6_RC_DB}" ]; then
        mv "${S6_RC_DB}" "${S6_RC_OLD}"
    fi

    _run_s6rc=""
    if [ "$(uname -m 2>/dev/null || true)" != "x86_64" ]; then
        if command -v qemu-x86_64-static >/dev/null 2>&1; then
            _run_s6rc="qemu-x86_64-static"
        elif command -v qemu-x86_64 >/dev/null 2>&1; then
            _run_s6rc="qemu-x86_64"
        else
            die "Cannot execute x86_64 s6-rc-compile on this host"
        fi
    fi
    # shellcheck disable=SC2086
    if ! ${_run_s6rc} "${S6_RC_COMPILE}" \
        "${S6_RC_STAGE}" "${S6_RC_SRC}" \
        >"${LOG_DIR}/s6-rc-compile.log" 2>&1; then
        # Restore the previous database so a failed rebuild does not destroy it.
        if [ -d "${S6_RC_OLD}" ]; then
            clean_dir "${S6_RC_DB}"
            mv "${S6_RC_OLD}" "${S6_RC_DB}"
        fi
        tail -n 40 "${LOG_DIR}/s6-rc-compile.log" >&2 || true
        die "s6-rc-compile failed; see ${LOG_DIR}/s6-rc-compile.log"
    fi
    [ -d "${S6_RC_STAGE}" ] || die "s6-rc-compile produced no database"

    clean_dir "${S6_RC_OLD}"
    clean_dir "${S6_RC_DB}"
    mv "${S6_RC_STAGE}" "${S6_RC_DB}"
fi

log "Rootfs population complete"
