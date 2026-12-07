#!/bin/sh
# posix-tests-vm.sh - run the Open POSIX Test Suite as root inside Miniposix
#
# The suite needs real root for scheduler policies, CAP_SYS_TIME, mlock and
# changing euid, which an unprivileged host namespace cannot provide. Boot the
# built Live ISO in QEMU, share the project tree over 9p, log in as the guest
# root (passwordless autologin on the serial console) and run the harness
# there. The suite is built once on the host; the guest only executes it.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "${SCRIPT_DIR}/.." && pwd)
# shellcheck source=scripts/lib.sh
. "${ROOT}/scripts/lib.sh"

: "${QEMU:=qemu-system-x86_64}"
: "${MEM:=2048M}"
: "${CPUS:=4}"
: "${ISO:=${BUILD_DIR}/miniposix-base-x86_64.iso}"
: "${POSIX_TEST_WORK:=${BUILD_DIR}/posix}"
: "${BOOT_TIMEOUT:=180}"
: "${VM_TIMEOUT:=5400}"
: "${SERIAL:=${BUILD_DIR}/posix-vm-serial}"
: "${SERIAL_LOG:=${LOG_DIR}/posix-vm-serial.log}"

require_cmd "${QEMU}" grep sed sleep mkfifo

[ -f "${ISO}" ] || die "ISO not found: ${ISO}; run 'make image' first"
[ -d "${POSIX_TEST_WORK}/posixtestsuite" ] || \
    die "no prebuilt suite in ${POSIX_TEST_WORK}; run tests/posix-tests.sh first"

ensure_dir "${LOG_DIR}"
rm -f "${SERIAL}.in" "${SERIAL}.out" "${SERIAL_LOG}"
# QEMU's pipe backend does not create the FIFOs; it opens ${SERIAL}.in for
# writing to the guest and ${SERIAL}.out for reading from it.
mkfifo "${SERIAL}.in" "${SERIAL}.out"
: >"${SERIAL_LOG}"

qemu_pid=""
reader_pid=""
cleanup() {
    [ -n "${reader_pid}" ] && kill "${reader_pid}" 2>/dev/null || true
    if [ -n "${qemu_pid}" ] && kill -0 "${qemu_pid}" 2>/dev/null; then
        kill "${qemu_pid}" 2>/dev/null || true
        wait "${qemu_pid}" 2>/dev/null || true
    fi
    rm -f "${SERIAL}.in" "${SERIAL}.out"
}
trap cleanup EXIT INT TERM

accel=""
[ -w /dev/kvm ] && accel="-accel kvm"

log "Booting ${ISO} with ${ROOT} shared over 9p"
# shellcheck disable=SC2086
"${QEMU}" ${accel} -m "${MEM}" -smp "${CPUS}" -display none -no-reboot \
    -cdrom "${ISO}" -boot d \
    -virtfs "local,path=${ROOT},mount_tag=src,security_model=none" \
    -device virtio-net-pci,netdev=net0 -netdev user,id=net0 \
    -serial "pipe:${SERIAL}" >/dev/null 2>&1 &
qemu_pid=$!

sleep 1
kill -0 "${qemu_pid}" 2>/dev/null || die "qemu failed to start"

exec 4>"${SERIAL}.in"
exec 3<>"${SERIAL}.out"
# Copy the console byte for byte: the shell prompt has no trailing newline, so
# a line-based reader would hold it back until the next command produced one.
( cat <&3 >>"${SERIAL_LOG}" ) &
reader_pid=$!

send() {
    printf '%s\r' "$1" >&4
}

wait_for() { # marker seconds
    _marker=$1
    _limit=$2
    _elapsed=0
    while ! grep -qF -- "${_marker}" "${SERIAL_LOG}" 2>/dev/null; do
        [ "${_elapsed}" -lt "${_limit}" ] || return 1
        sleep 1
        _elapsed=$((_elapsed + 1))
    done
}

log "Waiting for the guest root shell"
# The serial line is reset by getty and the autologin needs a moment, so an
# early command can be dropped; repeat the probe until the shell answers. Echo
# is turned off first so that a marker in the log always comes from a command
# that actually ran, never from the tty echoing what was typed.
_elapsed=0
while ! grep -qF -- 'root@miniposix' "${SERIAL_LOG}" 2>/dev/null; do
    [ "${_elapsed}" -lt "${BOOT_TIMEOUT}" ] || \
        die "guest did not reach a root shell; see ${SERIAL_LOG}"
    sleep 2
    _elapsed=$((_elapsed + 2))
done

log "Mounting ${ROOT} inside the guest"
# The tty echoes what is typed, so the markers are assembled by printf: the
# echoed command line never contains the string that is searched for, and a
# marker in the log always means the command really ran.
send "mkdir -p /src && mount -t 9p -o trans=virtio,version=9p2000.L src /src && printf 'MPVM_MOUNT_%s\n' OK || printf 'MPVM_MOUNT_%s\n' FAIL"
wait_for MPVM_MOUNT_ "${BOOT_TIMEOUT}" || die "guest did not mount the 9p share"
grep -qF MPVM_MOUNT_OK "${SERIAL_LOG}" || \
    die "guest could not mount ${ROOT}; see ${SERIAL_LOG}"

log "Running the POSIX suite as root inside the distro"
send "cd /src && POSIX_MODE=vm POSIX_SKIP_BUILD=1 MINIPOSIX_POSIX_NS=1 sh tests/posix-tests.sh; printf 'MPVM%s\n' \"RC=\$?\""
wait_for 'MPVMRC=' "${VM_TIMEOUT}" || \
    die "the suite did not finish within ${VM_TIMEOUT}s; see ${SERIAL_LOG}"

send "halt -p"
_elapsed=0
while kill -0 "${qemu_pid}" 2>/dev/null && [ "${_elapsed}" -lt 60 ]; do
    sleep 1
    _elapsed=$((_elapsed + 1))
done
kill "${qemu_pid}" 2>/dev/null || true
wait "${qemu_pid}" 2>/dev/null || true
qemu_pid=""

rc=$(sed -n 's/.*MPVMRC=\([0-9][0-9]*\).*/\1/p' "${SERIAL_LOG}" | tail -n 1)
[ -n "${rc}" ] || die "no exit status from the guest run; see ${SERIAL_LOG}"

if [ -f "${POSIX_TEST_WORK}/summary.txt" ]; then
    log "POSIX results: $(grep -E '^TOTAL ' "${POSIX_TEST_WORK}/summary.txt" | tail -n 1)"
fi
log "Serial console log: ${SERIAL_LOG}"

[ "${rc}" -eq 0 ] || die "POSIX tests failed as root inside Miniposix (rc=${rc})"
log "All POSIX conformance tests passed as root inside Miniposix"
