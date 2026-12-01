# lib.sh -- shared code for the LipOS package manager (pkg) and the system
# installer / recovery tool (pkg-base).
#
# POSIX sh only: no awk, no tar, no `local`, no arrays. Everything below works
# with the LipOS userland applets (sed, tr, cmp, cat, printf, sort, rm, ...).
#
# Repository format (a plain directory, normally a git checkout):
#   index.tsv              name \t version \t deps \t essential \t group \t description
#   pkgs/NAME/MANIFEST     type \t mode \t path \t target
#   pkgs/NAME/files/...    payload, mirrored onto /
# deps are comma separated, MANIFEST type is d (dir), f (file) or l (symlink),
# target is the symlink target or "-".

PKG_TOOL_VERSION=0.1.0
PKG_NAME=${PKG_NAME:-pkg}
PKG_REPO_CONF=/etc/pkg/repos.d
PKG_DB_DIR=/var/lib/pkg
PKG_CACHE_DIR=/var/cache/pkg
# Where packages come from (empty: the running system). pkg -r TARGET installs
# into TARGET but still reads the repositories of the running system.
PKG_SRC_ROOT=${PKG_SRC_ROOT:-}

msg()  { printf '%s\n' "$*"; }
ind()  { printf '  %s\n' "$*"; }
warn() { printf '%s: %s\n' "$PKG_NAME" "$*" >&2; }
die()  { printf '%s: %s\n' "$PKG_NAME" "$*" >&2; exit 1; }

# ------------------------------------------------------------------ filesystem

# rootp PATH -- prefix an absolute path with the target root (empty for /).
rootp() {
    case $1 in
        /*) printf '%s%s\n' "$R" "$1" ;;
        *)  printf '%s/%s\n' "$R" "$1" ;;
    esac
}

# rootp_src PATH -- prefix an absolute path with the package source root.
rootp_src() {
    case $1 in
        /*) printf '%s%s\n' "$PKG_SRC_ROOT" "$1" ;;
        *)  printf '%s/%s\n' "$PKG_SRC_ROOT" "$1" ;;
    esac
}

# dirpart PATH -- directory part of an absolute path (never empty).
dirpart() {
    case $1 in
        */*)
            __dp=${1%/*}
            [ -n "$__dp" ] || __dp=/
            printf '%s\n' "$__dp"
            ;;
        *) printf '.\n' ;;
    esac
}

pkg_set_root() {
    R=${1:-}
    while [ -n "$R" ] && [ "${R%/}" != "$R" ]; do
        R=${R%/}
    done
    PKG_ROOT=$R
    if [ -n "$R" ] && [ ! -d "$R" ]; then
        die "target root does not exist: $R"
    fi
}

pkg_tmp_init() {
    TMP=$(rootp /tmp)
    [ -d "$TMP" ] || mkdir -p "$TMP" || die "cannot create $TMP"
    TMP=$TMP/pkg.$$
    mkdir -p "$TMP" || die "cannot create $TMP"
    trap 'rm -rf "$TMP"' EXIT
}

# ------------------------------------------------------------------ repositories

# repo_configs -- "id|url" for every enabled *.repo file, in file name order.
repo_configs() {
    __rd=$(rootp_src "$PKG_REPO_CONF")
    [ -d "$__rd" ] || return 0
    for __rf in "$__rd"/*.repo; do
        [ -f "$__rf" ] || continue
        __rid=${__rf##*/}
        __rid=${__rid%.repo}
        __rurl=
        __ren=1
        while read -r __rl; do
            case $__rl in ''|'#'*) continue ;; esac
            __rk=${__rl%%=*}
            __rv=${__rl#*=}
            case $__rk in
                url) __rurl=$__rv ;;
                enabled) __ren=$__rv ;;
            esac
        done < "$__rf"
        [ "$__ren" = 1 ] || continue
        [ -n "$__rurl" ] || { warn "repo $__rid has no url, skipped"; continue; }
        printf '%s|%s\n' "$__rid" "$__rurl"
    done
}

# repo_local_path ID URL -- directory holding the unpacked repository.
repo_local_path() {
    case $2 in
        file://*) printf '%s\n' "$(rootp_src "${2#file://}")" ;;
        /*) printf '%s\n' "$(rootp_src "$2")" ;;
        ./*|../*) printf '%s\n' "$2" ;;
        *) printf '%s\n' "$(rootp_src "$PKG_CACHE_DIR/repos/$1")" ;;
    esac
}

# repo_indexes_to_file -- $TMP/repos ("id|url") and $TMP/indexes ("id|url|path").
repo_indexes_to_file() {
    repo_configs > "$TMP/repos"
    : > "$TMP/indexes"
    while read -r __il; do
        __ir=${__il%%|*}
        __iu=${__il#*|}
        __ip=$(repo_local_path "$__ir" "$__iu")
        if [ -f "$__ip/index.tsv" ]; then
            printf '%s|%s|%s\n' "$__ir" "$__iu" "$__ip" >> "$TMP/indexes"
        else
            warn "repo $__ir: no index.tsv in $__ip"
        fi
    done < "$TMP/repos"
}

# index.tsv line -> I1..I6
idx_split() {
    __is=$1
    I1=${__is%%	*}; __is=${__is#*	}
    I2=${__is%%	*}; __is=${__is#*	}
    I3=${__is%%	*}; __is=${__is#*	}
    I4=${__is%%	*}; __is=${__is#*	}
    I5=${__is%%	*}; I6=${__is#*	}
}

# MANIFEST line -> M1..M4
man_split() {
    __ms=$1
    M1=${__ms%%	*}; __ms=${__ms#*	}
    M2=${__ms%%	*}; __ms=${__ms#*	}
    M3=${__ms%%	*}; M4=${__ms#*	}
}

# ver_cmp A B -- prints -1, 0 or 1 (dot separated, non digits ignored).
ver_cmp() {
    __va=$1
    __vb=$2
    while [ -n "$__va" ] || [ -n "$__vb" ]; do
        case $__va in
            *.*) __vah=${__va%%.*}; __va=${__va#*.} ;;
            *)   __vah=$__va; __va= ;;
        esac
        case $__vb in
            *.*) __vbh=${__vb%%.*}; __vb=${__vb#*.} ;;
            *)   __vbh=$__vb; __vb= ;;
        esac
        __van=$(printf '%s' "$__vah" | sed 's/[^0-9]//g')
        __vbn=$(printf '%s' "$__vbh" | sed 's/[^0-9]//g')
        [ -n "$__van" ] || __van=0
        [ -n "$__vbn" ] || __vbn=0
        if [ "$__van" -gt "$__vbn" ]; then
            printf '1\n'
            return 0
        fi
        if [ "$__van" -lt "$__vbn" ]; then
            printf '%s\n' -1
            return 0
        fi
    done
    printf '0\n'
}

# find_pkg NAME -- sets FOUND_ID, FOUND_URL, FOUND_VER, FOUND_DEPS, FOUND_ESS,
# FOUND_GRP, FOUND_DESC to the newest version available. Returns 1 if absent.
find_pkg() {
    __fw=$1
    FOUND_ID=
    FOUND_URL=
    FOUND_VER=
    FOUND_DEPS=
    FOUND_ESS=0
    FOUND_GRP=
    FOUND_DESC=
    repo_indexes_to_file
    while read -r __fl; do
        __fr=${__fl%%|*}
        __frest=${__fl#*|}
        __fu=${__frest%%|*}
        __fp=${__frest#*|}
        while read -r __fline; do
            case $__fline in ''|'#'*) continue ;; esac
            idx_split "$__fline"
            [ "$I1" = "$__fw" ] || continue
            if [ -z "$FOUND_VER" ] || [ "$(ver_cmp "$I2" "$FOUND_VER")" = 1 ]; then
                FOUND_ID=$__fr
                FOUND_URL=$__fu
                FOUND_VER=$I2
                FOUND_DEPS=$I3
                FOUND_ESS=$I4
                FOUND_GRP=$I5
                FOUND_DESC=$I6
            fi
        done < "$__fp/index.tsv"
    done < "$TMP/indexes"
    [ -n "$FOUND_VER" ]
}

# all_available_to_file -- $TMP/avail with one index line per package name.
all_available_to_file() {
    repo_indexes_to_file
    : > "$TMP/avail"
    mkdir -p "$TMP/seen"
    while read -r __al; do
        __arest=${__al#*|}
        __ap=${__arest#*|}
        while read -r __aline; do
            case $__aline in ''|'#'*) continue ;; esac
            idx_split "$__aline"
            [ -n "$I1" ] || continue
            [ -f "$TMP/seen/$I1" ] && continue
            : > "$TMP/seen/$I1"
            printf '%s\n' "$__aline" >> "$TMP/avail"
        done < "$__ap/index.tsv"
    done < "$TMP/indexes"
}

# group_packages GROUP -- names of the packages in GROUP, one per line.
group_packages() {
    all_available_to_file
    while read -r __gl; do
        idx_split "$__gl"
        [ "$I5" = "$1" ] || continue
        [ -n "$I1" ] || continue
        printf '%s\n' "$I1"
    done < "$TMP/avail"
}

# ------------------------------------------------------------------ database

dbdir()       { rootp "$PKG_DB_DIR/db/$1"; }
worldfile()   { rootp "$PKG_DB_DIR/world"; }
is_installed(){ [ -d "$(dbdir "$1")" ]; }
inst_ver()    { cat "$(dbdir "$1")/VERSION" 2>/dev/null; }
inst_ess()    { cat "$(dbdir "$1")/ESS" 2>/dev/null; }
inst_deps()   { cat "$(dbdir "$1")/DEPS" 2>/dev/null; }

installed_list() {
    __ld=$(rootp "$PKG_DB_DIR/db")
    [ -d "$__ld" ] || return 0
    for __lp in "$__ld"/*; do
        [ -d "$__lp" ] || continue
        printf '%s\n' "${__lp##*/}"
    done | sort
}

essential_installed() {
    for __en in $(installed_list); do
        [ "$(inst_ess "$__en")" = 1 ] || continue
        printf '%s\n' "$__en"
    done
}

world_list() {
    __wf=$(worldfile)
    [ -f "$__wf" ] || return 0
    while read -r __wl; do
        [ -n "$__wl" ] || continue
        printf '%s\n' "$__wl"
    done < "$__wf"
}

world_has() {
    __whf=$(worldfile)
    [ -f "$__whf" ] || return 1
    while read -r __whl; do
        [ "$__whl" = "$1" ] && return 0
    done < "$__whf"
    return 1
}

world_add() {
    world_has "$1" && return 0
    mkdir -p "$(dirpart "$(worldfile)")" || return 1
    printf '%s\n' "$1" >> "$(worldfile)"
}

world_del() {
    __wdf=$(worldfile)
    [ -f "$__wdf" ] || return 0
    : > "$TMP/world.keep"
    while read -r __wdl; do
        [ "$__wdl" = "$1" ] && continue
        [ -n "$__wdl" ] || continue
        printf '%s\n' "$__wdl" >> "$TMP/world.keep"
    done < "$__wdf"
    cp "$TMP/world.keep" "$__wdf"
}

# ------------------------------------------------------------------ dependency order

dep_words() { printf '%s\n' "$1" | tr ',' ' '; }

# resolve_list PKG... -- fills ORDER (dependencies first) and RESOLVED.
resolve_list() {
    RESOLVED=" "
    ORDER=""
    for __ra in "$@"; do
        resolve_one "$__ra" || return 1
    done
    return 0
}

resolve_one() {
    case $RESOLVED in *" $1 "*) return 0 ;; esac
    if ! find_pkg "$1"; then
        warn "no such package: $1"
        return 1
    fi
    for __rdep in $(dep_words "$FOUND_DEPS"); do
        resolve_one "$__rdep" || return 1
    done
    RESOLVED="$RESOLVED$1 "
    ORDER="$ORDER $1"
    return 0
}

# dependents_of PKG -- installed packages that list PKG as a dependency.
dependents_of() {
    for __do in $(installed_list); do
        case ",$(inst_deps "$__do")," in
            *",$1,"*) printf '%s\n' "$__do" ;;
        esac
    done
}

# ------------------------------------------------------------------ install / remove

is_config() {
    case $1 in
        /etc/*) return 0 ;;
        *) return 1 ;;
    esac
}

# unpack_pkg NAME SRCDIR -- copy the payload onto the target root.
unpack_pkg() {
    __un=$1
    __usrc=$2
    # Two phases: directories and regular files first, symlinks afterwards.
    # Applets like ln and chmod are symlinks into the multicall binary, so
    # creating them before /bin/user is back would leave them dangling.
    __uphase=1
    while [ "$__uphase" -le 2 ]; do
        while read -r __ul; do
        case $__ul in ''|'#'*) continue ;; esac
        man_split "$__ul"
        __utype=$M1
        __umode=$M2
        __upath=$M3
        __utgt=$M4
        __udst=$(rootp "$__upath")
        if [ "$__uphase" = 1 ]; then
            case $__utype in
                f|d) ;;
                *) continue ;;
            esac
        else
            [ "$__utype" = l ] || continue
        fi
        case $__utype in
            d)
                mkdir -p "$__udst" || die "cannot create $__udst"
                chmod "$__umode" "$__udst" 2>/dev/null
                ;;
            l)
                mkdir -p "$(dirpart "$__upath")" || die "cannot create $(dirpart "$__upath")"
                rm -f "$__udst"
                ln -s "$__utgt" "$__udst" || die "cannot create symlink $__udst"
                ;;
            f)
                __usrcfile=$__usrc/files$__upath
                [ -f "$__usrcfile" ] || die "corrupt package $__un: missing $__usrcfile"
                mkdir -p "$(dirpart "$__upath")" || die "cannot create $(dirpart "$__upath")"
                if is_config "$__upath" && [ -f "$__udst" ] && ! cmp -s "$__usrcfile" "$__udst"; then
                    cp "$__usrcfile" "$__udst.pkgnew" || die "cannot write $__udst.pkgnew"
                    chmod "$__umode" "$__udst.pkgnew" 2>/dev/null
                    warn "config kept: $__upath (new version in $__upath.pkgnew)"
                else
                    # write beside the target and rename: the old file (possibly
                    # a running binary such as /bin/user) is never missing
                    __utmp=$__udst.pkg-tmp
                    cp "$__usrcfile" "$__utmp" || die "cannot write $__utmp"
                    chmod "$__umode" "$__utmp" 2>/dev/null
                    mv "$__utmp" "$__udst" || die "cannot replace $__udst"
                fi
                ;;
            *)
                warn "unknown manifest type '$__utype' for $__upath"
                ;;
        esac
        done < "$__usrc/MANIFEST"
        __uphase=$((__uphase + 1))
    done
}

# install_pkg NAME -- unpack NAME from the best repo and record it in the DB.
install_pkg() {
    find_pkg "$1" || die "no such package: $1"
    __iver=$FOUND_VER
    __irepo=$(repo_local_path "$FOUND_ID" "$FOUND_URL")
    __isrc=$__irepo/pkgs/$1
    [ -f "$__isrc/MANIFEST" ] || die "broken package $1: no MANIFEST in $__isrc"
    if [ "$OPT_DRY" = 1 ]; then
        msg "would install $1-$__iver"
        return 0
    fi
    if is_installed "$1"; then
        msg "upgrading $1-$(inst_ver "$1") -> $__iver"
    else
        msg "installing $1-$__iver"
    fi
    unpack_pkg "$1" "$__isrc"
    __idb=$(dbdir "$1")
    mkdir -p "$__idb" || die "cannot create $__idb"
    cp "$__isrc/MANIFEST" "$__idb/MANIFEST"
    printf '%s\n' "$__iver"      > "$__idb/VERSION"
    printf '%s\n' "$FOUND_DEPS"  > "$__idb/DEPS"
    printf '%s\n' "$FOUND_GRP"   > "$__idb/GROUP"
    printf '%s\n' "$FOUND_ESS"   > "$__idb/ESS"
    printf '%s\n' "$FOUND_ID"    > "$__idb/REPO"
    return 0
}

# install_if_needed NAME -- install/upgrade only when the repo is newer.
install_if_needed() {
    if is_installed "$1" && [ "$OPT_FORCE" != 1 ]; then
        if find_pkg "$1"; then
            [ "$(ver_cmp "$FOUND_VER" "$(inst_ver "$1")")" = 1 ] || return 0
        else
            return 0
        fi
    fi
    install_pkg "$1"
}

# remove_pkg NAME -- delete the files of NAME and drop it from the database.
remove_pkg() {
    __rn=$1
    __rdb=$(dbdir "$__rn")
    [ -d "$__rdb" ] || { warn "not installed: $__rn"; return 1; }
    msg "removing $__rn-$(inst_ver "$__rn")"
    if [ -f "$__rdb/MANIFEST" ]; then
        : > "$TMP/dirs"
        while read -r __rl; do
            case $__rl in ''|'#'*) continue ;; esac
            man_split "$__rl"
            case $M1 in
                f|l) rm -f "$(rootp "$M3")" ;;
                d)   printf '%s\n' "$M3" >> "$TMP/dirs" ;;
            esac
        done < "$__rdb/MANIFEST"
        # rmdir only removes empty directories; repeat a few passes so that
        # parents become empty after their children are gone.
        __rpass=0
        __ragain=1
        while [ "$__ragain" = 1 ] && [ "$__rpass" -lt 8 ]; do
            __ragain=0
            __rpass=$((__rpass + 1))
            while read -r __rdir; do
                if rmdir "$(rootp "$__rdir")" 2>/dev/null; then
                    __ragain=1
                fi
            done < "$TMP/dirs"
        done
    fi
    rm -rf "$__rdb"
    world_del "$__rn"
    msg "removed $__rn"
}
