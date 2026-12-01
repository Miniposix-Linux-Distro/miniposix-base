#!/bin/sh
# pkg-base -- LipOS system installer and recovery tool.
#
#   pkg-base install system /mnt     install a whole LipOS root into /mnt
#   pkg-base install system /mnt -f  overwrite an existing installation
#   pkg-base verify                  check that every essential file exists
#   pkg-base repair                  reinstall essential packages (recovery)
#   pkg-base repair sh               reinstall one package
#   pkg-base list                    essential packages and their state
#
# It installs from the same packages as pkg, so a deleted /bin/sh, init or
# getty can be restored from the repository shipped with the image.

PKG_NAME=pkg-base
PKG_LIB=${PKG_LIB:-/usr/lib/pkg/lib.sh}
. "$PKG_LIB" || { echo "pkg-base: cannot load $PKG_LIB" >&2; exit 1; }

OPT_YES=0
OPT_FORCE=0
OPT_DRY=0
PKG_ROOT=
BASE_GROUP=system
LIPOS_VERSION=0.1

usage() {
    cat <<'EOF'
pkg-base 0.1.0 -- LipOS system installer and recovery tool

usage: pkg-base [-r ROOT] [-y] [-f] [-n] COMMAND [ARG...]

commands:
  install system [TARGET]   install a complete LipOS system into TARGET (/mnt)
  install PACKAGE...        install/reinstall individual packages
  verify                    check that all essential files are present
  repair [PACKAGE...]       reinstall essential (or named) packages
  list                      list essential packages with their state

options:
  -r, --root DIR   operate on another root (default: this system)
  -y, --yes        do not ask for confirmation
  -f, --force      overwrite / reinstall even if current
  -n, --dry-run    only print what would be done
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        -r|--root)
            [ $# -ge 2 ] || die "-r needs a directory"
            PKG_ROOT=$2
            shift 2
            ;;
        --root=*) PKG_ROOT=${1#--root=}; shift ;;
        -y|--yes) OPT_YES=1; shift ;;
        -f|--force) OPT_FORCE=1; shift ;;
        -n|--dry-run) OPT_DRY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) die "unknown option: $1 (see pkg-base help)" ;;
        *) break ;;
    esac
done

export PKG_SRC_ROOT
pkg_set_root "$PKG_ROOT"
pkg_tmp_init

pkg_cmd() {
    pkg "$@"
}

# ---------------------------------------------------------------- commands

install_system() {
    __t=${1:-/mnt}
    while [ -n "$__t" ] && [ "${__t%/}" != "$__t" ]; do
        __t=${__t%/}
    done
    [ -n "$__t" ] || die "usage: pkg-base install system TARGET"
    [ -d "$__t" ] || mkdir -p "$__t" || die "cannot create $__t"
    if [ -f "$__t/sbin/init" ] && [ "$OPT_FORCE" != 1 ]; then
        die "$__t already holds a LipOS installation (use -f to overwrite)"
    fi

    msg "installing LipOS $LIPOS_VERSION into $__t"
    for __d in bin sbin usr/bin usr/lib/pkg etc/services.d etc/pkg/repos.d etc/pkg/ssh \
                dev proc sys run tmp root home mnt var/lib/pkg/db var/cache/pkg \
                boot boot/efi/EFI/BOOT; do
        mkdir -p "$__t/$__d" || die "cannot create $__t/$__d"
    done
    chmod 1777 "$__t/tmp" 2>/dev/null

    __set=$(group_packages "$BASE_GROUP")
    [ -n "$__set" ] || die "no packages in group '$BASE_GROUP' (is a repo configured?)"
    resolve_list $__set || die "cannot resolve the system package set"

    if [ "$OPT_DRY" = 1 ]; then
        for __p in $ORDER; do
            msg "would install $__p"
        done
        return 0
    fi

    for __p in $ORDER; do
        msg "  $__p"
        pkg -r "$__t" -y -f install "$__p" || die "failed to install $__p"
    done

    # carry the package cache over, so pkg works inside the new system
    __src_cache=$(rootp_src "$PKG_CACHE_DIR")
    if [ -d "$__src_cache" ] && [ "$__t" != "$(rootp_src /)" ]; then
        msg "copying the package cache into $__t"
        mkdir -p "$__t/var/cache"
        rm -rf "$__t/var/cache/pkg"
        cp -r "$__src_cache" "$__t/var/cache" || warn "cannot copy the package cache"
    fi

    # boot: the firmware finds EFI/BOOT/BOOTX64.EFI on the ESP (removable path)
    __esp=$__t/boot/efi
    for __b in "$__t/boot/vmlinuz" "$__t/boot/EFI/BOOT/BOOTX64.EFI"; do
        [ -f "$__b" ] || { warn "missing $__b, boot loader not installed"; continue; }
        case $__b in
            *BOOTX64.EFI)
                mkdir -p "$__esp/EFI/BOOT"
                cp "$__b" "$__esp/EFI/BOOT/BOOTX64.EFI" || warn "cannot write $__esp/EFI/BOOT/BOOTX64.EFI"
                ;;
            *)
                cp "$__b" "$__esp/vmlinuz" || warn "cannot write $__esp/vmlinuz"
                ;;
        esac
    done

    cat > "$__t/etc/fstab" <<'EOF'
# <file system>        <mount point> <type>    <options>                 <dump> <pass>
PARTLABEL=LIPOS_ROOT   /             btrfs     rw,noatime,compress=zstd:3   0      1
PARTLABEL=LIPOS_ESP    /boot/efi     vfat      rw,umask=0077                0      2
proc                   /proc         proc      defaults                     0      0
sysfs                  /sys          sysfs     defaults                     0      0
devtmpfs               /dev          devtmpfs  mode=0755                    0      0
tmpfs                  /tmp          tmpfs     mode=1777                    0      0
EOF

    msg ""
    msg "done: LipOS $LIPOS_VERSION installed into $__t"
    msg ""
    msg "next steps:"
    msg "  1. the target root filesystem must be mounted at $__t"
    msg "  2. the ESP must be mounted at $__t/boot/efi before booting"
    msg "     (BOOTX64.EFI + vmlinuz are already there)"
    msg "  3. reboot; the firmware boots EFI/BOOT/BOOTX64.EFI"
    msg "     kernel cmdline: root=PARTLABEL=LIPOS_ROOT"
    msg ""
    msg "deleted something later?  pkg-base repair   (from this or the live system)"
}

verify_system() {
    __vchecked=0
    __vbad=0
    for __vn in $(installed_list); do
        [ "$(inst_ess "$__vn")" = 1 ] || continue
        __vdb=$(dbdir "$__vn")
        [ -f "$__vdb/MANIFEST" ] || continue
        while read -r __vl; do
            case $__vl in ''|'#'*) continue ;; esac
            man_split "$__vl"
            __vchecked=$((__vchecked + 1))
            case $M1 in
                d)
                    [ -d "$(rootp "$M3")" ] && continue
                    __vbad=$((__vbad + 1))
                    printf '  missing: %s (directory, %s)\n' "$M3" "$__vn"
                    ;;
                *)
                    [ -e "$(rootp "$M3")" ] && continue
                    __vbad=$((__vbad + 1))
                    printf '  missing: %s (%s)\n' "$M3" "$__vn"
                    ;;
            esac
        done < "$__vdb/MANIFEST"
    done
    if [ "$__vbad" = 0 ]; then
        msg "ok: $__vchecked files of the essential packages are present"
        return 0
    fi
    msg "$__vbad of $__vchecked essential files are missing"
    return 1
}

repair_system() {
    if [ $# -gt 0 ]; then
        __rset="$*"
    else
        __rset=$(essential_installed)
    fi
    [ -n "$__rset" ] || die "no essential packages installed"
    msg "repairing:$(printf ' %s' $__rset)"
    __rc=0
    for __rp in $__rset; do
        if [ -n "$PKG_ROOT" ]; then
            pkg -r "$PKG_ROOT" -y -f install "$__rp" || __rc=1
        else
            pkg -y -f install "$__rp" || __rc=1
        fi
    done
    [ "$__rc" = 0 ] || die "repair failed"
    verify_system
}

cmd_install() {
    if [ "$1" = "system" ]; then
        shift
        install_system "${1:-/mnt}"
        return 0
    fi
    [ $# -gt 0 ] || die "usage: pkg-base install system [TARGET] | install PACKAGE..."
    if [ -n "$PKG_ROOT" ]; then
        pkg -r "$PKG_ROOT" -y install "$@"
    else
        pkg -y install "$@"
    fi
}

cmd_list() {
    for __n in $(essential_installed); do
        printf '%s %s (essential)\n' "$__n" "$(inst_ver "$__n")"
    done
    __all=$(installed_list)
    [ -n "$__all" ] || { ind "nothing installed"; return 0; }
    for __n in $__all; do
        [ "$(inst_ess "$__n")" = 1 ] && continue
        printf '%s %s\n' "$__n" "$(inst_ver "$__n")"
    done
}

# ---------------------------------------------------------------- dispatch

cmd=${1:-help}
[ $# -gt 0 ] && shift

case $cmd in
    install) cmd_install "$@" ;;
    verify|check|fsck) verify_system ;;
    repair|fix|restore) repair_system "$@" ;;
    list|ls) cmd_list ;;
    help|"") usage ;;
    *) die "unknown command: $cmd (see pkg-base help)" ;;
esac
