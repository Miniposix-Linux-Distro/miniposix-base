#!/bin/sh
# qemu-install-test.sh - exercise miniposix-install on a virtual disk
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "${SCRIPT_DIR}/.." && pwd)

: "${QEMU:=qemu-system-x86_64}"
: "${QEMU_IMG:=qemu-img}"
: "${MEM:=1024M}"
: "${CPUS:=4}"
: "${DISK:=${ROOT}/build/disk.qcow2}"
: "${DISK_SIZE:=4G}"
: "${ISO:=${ROOT}/build/miniposix-base-x86_64.iso}"
: "${OVMF_CODE:=/usr/share/OVMF/x64/OVMF_CODE.4m.fd}"

usage() {
    cat >&2 <<EOF
usage: $0 <command>

commands:
  create   create a ${DISK_SIZE} qcow2 disk at ${DISK}
  install  boot the ISO with the disk attached (qemu -m 1024 -smp 4); log in
           as root and run:
               miniposix-install -a /dev/vda
           then power off the VM
  bios     boot the installed disk with SeaBIOS
  uefi     boot the installed disk with OVMF
  all      create, then run install, bios and uefi in sequence

environment overrides: QEMU, QEMU_IMG, MEM, CPUS (default 4), DISK,
                       DISK_SIZE, ISO, OVMF_CODE
EOF
    exit 2
}

[ $# -eq 1 ] || usage

need_disk() {
    [ -f "${DISK}" ] || {
        echo "disk not found: ${DISK} (run '$0 create')" >&2
        exit 1
    }
}

vm_common() {
    printf '%s\n' \
        "${QEMU}" \
        -m "${MEM}" \
        -smp "${CPUS}"
}

run_install() {
    need_disk
    [ -f "${ISO}" ] || {
        echo "ISO not found: ${ISO}" >&2
        exit 1
    }
    echo "Log in as root (empty password), then run:"
    echo "    miniposix-install -a /dev/vda"
    echo "When the installer finishes, run: halt -p"
    # shellcheck disable=SC2046
    exec $(vm_common) \
        -drive "file=${DISK},if=virtio,format=qcow2" \
        -cdrom "${ISO}" \
        -boot d \
        -nographic \
        -no-reboot
}

run_bios() {
    need_disk
    # shellcheck disable=SC2046
    exec $(vm_common) \
        -drive "file=${DISK},if=virtio,format=qcow2" \
        -boot c \
        -nographic \
        -no-reboot
}

run_uefi() {
    need_disk
    [ -f "${OVMF_CODE}" ] || {
        echo "OVMF firmware not found: ${OVMF_CODE}" >&2
        exit 1
    }
    # shellcheck disable=SC2046
    exec $(vm_common) \
        -drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}" \
        -drive "file=${DISK},if=virtio,format=qcow2" \
        -boot c \
        -nographic \
        -no-reboot
}

case $1 in
    create)
        command -v "${QEMU_IMG}" >/dev/null 2>&1 || {
            echo "missing ${QEMU_IMG}" >&2
            exit 1
        }
        [ -f "${DISK}" ] && {
            echo "already exists: ${DISK}"
            exit 0
        }
        "${QEMU_IMG}" create -f qcow2 "${DISK}" "${DISK_SIZE}"
        ;;
    install) run_install ;;
    bios) run_bios ;;
    uefi) run_uefi ;;
    all)
        "$0" create
        "$0" install
        "$0" bios
        "$0" uefi
        ;;
    *) usage ;;
esac
