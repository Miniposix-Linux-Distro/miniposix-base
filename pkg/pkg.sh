#!/bin/sh
# pkg -- LipOS package manager.
#
#   pkg i vim            install vim (alias of install)
#   pkg u                upgrade the whole system
#   pkg u vim            upgrade only vim
#   pkg rm vim           remove vim
#   pkg ls               installed packages
#
# Repositories live in /etc/pkg/repos.d/*.repo (url=DIR or url=git@...).

PKG_LIB=${PKG_LIB:-/usr/lib/pkg/lib.sh}
. "$PKG_LIB" || { echo "pkg: cannot load $PKG_LIB" >&2; exit 1; }

OPT_YES=0
OPT_FORCE=0
OPT_DRY=0
PKG_ROOT=

usage() {
    cat <<'EOF'
pkg 0.1.0 -- LipOS package manager

usage: pkg [-r ROOT] [-y] [-f] [-n] COMMAND [ARG...]

commands:
  install, i, add PACKAGE...     install packages (dependencies included)
  remove, rm, del PACKAGE...     remove packages
  update, u [PACKAGE...]         upgrade the whole system, or only PACKAGE...
  list, ls [installed|available|upgradable|world]
  search PATTERN                 search package names and descriptions
  info PACKAGE                   show what the repository knows about PACKAGE
  files PACKAGE                  list the files of an installed package
  owns PATH                      print the package that owns PATH
  repo [list|sync|add NAME URL]  show, sync or add repositories
  version                        print the pkg version

options:
  -r, --root DIR   operate on another root (e.g. -r /mnt)
  -y, --yes        do not ask for confirmation
  -f, --force      reinstall even when the version is current
  -n, --dry-run    only print what would be done
EOF
}

# ---------------------------------------------------------------- arg parsing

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
        -*) die "unknown option: $1 (see pkg help)" ;;
        *) break ;;
    esac
done

PKG_NAME=pkg
export PKG_SRC_ROOT
pkg_set_root "$PKG_ROOT"
pkg_tmp_init

cmd=${1:-help}
[ $# -gt 0 ] && shift

# ---------------------------------------------------------------- commands

cmd_install() {
    [ $# -gt 0 ] || die "usage: pkg install PACKAGE..."
    resolve_list "$@" || exit 1
    for __ip in $ORDER; do
        install_if_needed "$__ip" || exit 1
    done
    for __ip in "$@"; do
        [ "$OPT_DRY" = 1 ] || world_add "$__ip"
    done
}

cmd_update() {
    __uexplicit=0
    [ $# -gt 0 ] && __uexplicit=1
    if [ "$__uexplicit" = 0 ]; then
        __unames=$(installed_list)
        [ -n "$__unames" ] || die "no packages installed"
    else
        __unames="$*"
    fi
    __utodo=
    for __un in $__unames; do
        if ! is_installed "$__un"; then
            if [ "$__uexplicit" = 1 ]; then
                ind "$__un: not installed, will install"
                __utodo="$__utodo $__un"
            fi
            continue
        fi
        if ! find_pkg "$__un"; then
            ind "$__un: not available in any repo, skipped"
            continue
        fi
        __uhave=$(inst_ver "$__un")
        if [ "$(ver_cmp "$FOUND_VER" "$__uhave")" = 1 ]; then
            ind "$__un: $__uhave -> $FOUND_VER"
            __utodo="$__utodo $__un"
        elif [ "$__uexplicit" = 1 ]; then
            ind "$__un: $__uhave is up to date"
        fi
    done
    if [ -z "$__utodo" ]; then
        [ "$__uexplicit" = 1 ] || msg "system is up to date"
        return 0
    fi
    msg "upgrading:$__utodo"
    resolve_list $__utodo || exit 1
    for __up in $ORDER; do
        install_if_needed "$__up" || exit 1
    done
    for __up in $__utodo; do
        [ "$OPT_DRY" = 1 ] || world_add "$__up"
    done
}

cmd_remove() {
    [ $# -gt 0 ] || die "usage: pkg remove PACKAGE..."
    for __rp in "$@"; do
        if ! is_installed "$__rp"; then
            warn "not installed: $__rp"
            continue
        fi
        __rdeps=$(dependents_of "$__rp")
        if [ -n "$__rdeps" ]; then
            warn "installed packages depend on $__rp: $(printf '%s ' $__rdeps)"
            if [ "$OPT_YES" != 1 ]; then
                warn "use -y to remove it anyway"
                continue
            fi
        fi
        remove_pkg "$__rp" || exit 1
    done
}

cmd_list() {
    case ${1:-installed} in
        installed|"")
            installed_list | while read -r __ln; do
                printf '%s %s\n' "$__ln" "$(inst_ver "$__ln")"
            done
            ;;
        available|all)
            all_available_to_file
            while read -r __ll; do
                idx_split "$__ll"
                printf '%s %s\t%s\n' "$I1" "$I2" "$I6"
            done < "$TMP/avail"
            ;;
        upgradable|updates)
            for __ln in $(installed_list); do
                find_pkg "$__ln" || continue
                if [ "$(ver_cmp "$FOUND_VER" "$(inst_ver "$__ln")")" = 1 ]; then
                    printf '%s %s -> %s\n' "$__ln" "$(inst_ver "$__ln")" "$FOUND_VER"
                fi
            done
            ;;
        world) world_list ;;
        *) die "usage: pkg list [installed|available|upgradable|world]" ;;
    esac
}

cmd_search() {
    [ $# -gt 0 ] || die "usage: pkg search PATTERN"
    __sp=$1
    all_available_to_file
    __snone=1
    while read -r __sl; do
        idx_split "$__sl"
        case "$I1|$I6" in
            *"$__sp"*)
                printf '%s %s\t%s\n' "$I1" "$I2" "$I6"
                __snone=0
                ;;
        esac
    done < "$TMP/avail"
    [ "$__snone" = 1 ] && ind "no package matches $__sp"
    return 0
}

cmd_info() {
    [ $# -gt 0 ] || die "usage: pkg info PACKAGE"
    __in=$1
    if find_pkg "$__in"; then
        msg "name        $__in"
        msg "version     $FOUND_VER"
        msg "repository  $FOUND_ID"
        msg "group       $FOUND_GRP"
        msg "essential   $FOUND_ESS"
        msg "depends     ${FOUND_DEPS:-none}"
        msg "description $FOUND_DESC"
    else
        warn "not in any repository: $__in"
    fi
    if is_installed "$__in"; then
        msg "installed   $(inst_ver "$__in")"
    else
        msg "installed   no"
    fi
}

cmd_files() {
    [ $# -gt 0 ] || die "usage: pkg files PACKAGE"
    __fn=$1
    is_installed "$__fn" || die "not installed: $__fn"
    __fdb=$(dbdir "$__fn")
    while read -r __fl; do
        man_split "$__fl"
        printf '%s %s\n' "$M2" "$M3"
    done < "$__fdb/MANIFEST"
}

cmd_owns() {
    [ $# -gt 0 ] || die "usage: pkg owns PATH"
    __op=$1
    __ofound=0
    for __opkg in $(installed_list); do
        __odb=$(dbdir "$__opkg")
        [ -f "$__odb/MANIFEST" ] || continue
        while read -r __ol; do
            man_split "$__ol"
            if [ "$M3" = "$__op" ]; then
                printf '%s\n' "$__opkg"
                __ofound=1
            fi
        done < "$__odb/MANIFEST"
    done
    [ "$__ofound" = 1 ] || { warn "no package owns $__op"; return 1; }
}

cmd_repo() {
    __action=${1:-list}
    [ $# -gt 0 ] && shift
    case $__action in
        list|"")
            repo_configs | while read -r __cl; do
                __cid=${__cl%%|*}
                __curl=${__cl#*|}
                case $__curl in
                    /*|./*|../*|file://*) printf '%s\t%s\n' "$__cid" "$__curl" ;;
                    *) printf '%s\t%s (git)\n' "$__cid" "$__curl" ;;
                esac
            done
            ;;
        add)
            __nid=${1:-}
            __nurl=${2:-}
            [ -n "$__nid" ] && [ -n "$__nurl" ] || die "usage: pkg repo add NAME URL"
            __cdir=$(rootp "$PKG_REPO_CONF")
            mkdir -p "$__cdir" || die "cannot create $__cdir"
            printf '# added by pkg repo add\nurl=%s\nenabled=1\n' "$__nurl" > "$__cdir/$__nid.repo"
            msg "repo $__nid -> $__nurl"
            ;;
        sync|update)
            repo_configs > "$TMP/repos"
            while read -r __yl; do
                __yid=${__yl%%|*}
                __yurl=${__yl#*|}
                case $__yurl in
                    /*|./*|../*|file://*)
                        ind "$__yid: local, nothing to sync"
                        continue
                        ;;
                esac
                __ydir=$(rootp "$PKG_CACHE_DIR/repos/$__yid")
                if ! type git >/dev/null 2>&1; then
                    warn "$__yid is a remote repo but git is not installed"
                    ind "clone it on the host and use url=/path/to/repo"
                    continue
                fi
                if [ -d "$__ydir/.git" ]; then
                    msg "updating $__yid ($__yurl)"
                    ( cd "$__ydir" && git pull --ff-only )
                else
                    msg "cloning $__yid ($__yurl)"
                    rm -rf "$__ydir"
                    mkdir -p "$(dirpart "$__ydir")"
                    GIT_SSH_COMMAND="ssh -i /etc/pkg/ssh/id_ed25519 -o StrictHostKeyChecking=accept-new" \
                        git clone --depth 1 "$__yurl" "$__ydir" || \
                        warn "git clone failed for $__yid"
                fi
            done < "$TMP/repos"
            ;;
        *) die "usage: pkg repo [list|sync|add NAME URL]" ;;
    esac
}

# ---------------------------------------------------------------- dispatch

case $cmd in
    install|i|add)       cmd_install "$@" ;;
    remove|rm|del|delete) cmd_remove "$@" ;;
    update|u|upgrade|up) cmd_update "$@" ;;
    list|ls)             cmd_list "$@" ;;
    search|s|find)       cmd_search "$@" ;;
    info|show)           cmd_info "$@" ;;
    files|contents)      cmd_files "$@" ;;
    owns|which)          cmd_owns "$@" ;;
    repo|repos)          cmd_repo "$@" ;;
    version)             msg "pkg $PKG_TOOL_VERSION" ;;
    help|"")             usage ;;
    *) die "unknown command: $cmd (see pkg help)" ;;
esac
