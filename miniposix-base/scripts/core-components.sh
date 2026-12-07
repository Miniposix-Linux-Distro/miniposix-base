#!/bin/sh
# core-components.sh - keep the system-critical upstream components current
#
# The distro pins every upstream component in the build scripts
# (`: "${X_VERSION:=...}"` plus its SHA256). This tool is the single entry point
# that knows where each component comes from and how to find its latest
# release, so the pins can be checked and bumped without editing everything by
# hand. `.github/workflows/core-update.yml` runs it on a schedule and opens a
# pull request with the result.
#
# usage: core-components.sh [check|update|list] [component...]
#
#   check   compare the pins with upstream (default); no changes
#   update  bump the pinned version and SHA256 of every auto component that has
#           a newer upstream release
#   list    print the catalogue as TSV (name, script, var, version, latest)
#
# Components marked "manual" carry local patches or need a coordinated change
# (kernel config, musl patch, bootloader syntax), so they are reported but never
# bumped automatically.
#
# GNU sort -V is required for version ordering; the script runs on the build
# host and in CI, not inside the distro.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "${SCRIPT_DIR}/.." && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

require_cmd curl sed sort sha256sum tar

TMPDIR=${TMPDIR:-/tmp}
WORK=$(mktemp -d "${TMPDIR}/core-components.XXXXXX")
trap 'rm -rf "${WORK}"' EXIT INT TERM

get() {
    curl -fsSL --max-time 20 -A "miniposix-core/1.0" "$1"
}

# name <TAB> script <TAB> variable prefix <TAB> latest source <TAB> tarball URL
# latest source: github:OWNER/REPO or github:OWNER/REPO|TAG-PREFIX or
#                sed:URL|SED-PROGRAM; TAG-PREFIX is a literal release-tag prefix
#                (libfuse tags releases as fuse-3.x.y)
# tarball URL: @V@ is the version, @MM@ the major.minor pair
catalog() {
    cat <<'EOF'
dash	scripts/04-build-userland.sh	DASH	sed:http://gondor.apana.org.au/~herbert/dash/files/|s/.*dash-([0-9][0-9.]*)\.tar\.gz.*/\1/p	http://gondor.apana.org.au/~herbert/dash/files/dash-@V@.tar.gz	yes	packages/dash/build
libarchive	scripts/04-build-userland.sh	LIBARCHIVE	github:libarchive/libarchive	https://www.libarchive.org/downloads/libarchive-@V@.tar.xz	yes	packages/libarchive/build
iproute2	scripts/06-build-network.sh	IPROUTE2	sed:https://www.kernel.org/pub/linux/utils/net/iproute2/|s/.*iproute2-([0-9][0-9.]*)\.tar\.xz.*/\1/p	https://www.kernel.org/pub/linux/utils/net/iproute2/iproute2-@V@.tar.xz	yes	packages/iproute2/build
libressl	scripts/07-build-crypto.sh	LIBRESSL	sed:https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/|s/.*libressl-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-@V@.tar.gz	yes	packages/libressl/build
skalibs	scripts/05-build-init.sh	SKALIBS	sed:https://skarnet.org/software/skalibs/|s/.*skalibs-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://skarnet.org/software/skalibs/skalibs-@V@.tar.gz	yes	packages/s6/build packages/mdevd/build
execline	scripts/05-build-init.sh	EXECLINE	sed:https://skarnet.org/software/execline/|s/.*execline-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://skarnet.org/software/execline/execline-@V@.tar.gz	yes	packages/s6/build
s6	scripts/05-build-init.sh	S6	sed:https://skarnet.org/software/s6/|s/.*s6-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://skarnet.org/software/s6/s6-@V@.tar.gz	yes	packages/s6/build
s6-rc	scripts/05-build-init.sh	S6_RC	sed:https://skarnet.org/software/s6-rc/|s/.*s6-rc-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://skarnet.org/software/s6-rc/s6-rc-@V@.tar.gz	yes	packages/s6/build
s6-linux-init	scripts/05-build-init.sh	S6_LINUX_INIT	sed:https://skarnet.org/software/s6-linux-init/|s/.*s6-linux-init-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://skarnet.org/software/s6-linux-init/s6-linux-init-@V@.tar.gz	yes	packages/s6/build
mdevd	scripts/05-build-init.sh	MDEVD	sed:https://skarnet.org/software/mdevd/|s/.*mdevd-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://skarnet.org/software/mdevd/mdevd-@V@.tar.gz	yes	packages/mdevd/build
zlib	scripts/10-build-packages.sh	ZLIB	sed:https://zlib.net/|s/.*zlib-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://zlib.net/fossils/zlib-@V@.tar.gz	yes	packages/zlib/build
xz	scripts/10-build-packages.sh	XZ	github:tukaani-project/xz	https://github.com/tukaani-project/xz/releases/download/v@V@/xz-@V@.tar.xz	yes	packages/xz/build
fuse3	scripts/10-build-packages.sh	FUSE3	github:libfuse/libfuse|fuse-	https://github.com/libfuse/libfuse/releases/download/fuse-@V@/fuse-@V@.tar.gz	yes	packages/fuse3/build
zstd	scripts/10-build-packages.sh	ZSTD	github:meta/zstd	https://github.com/meta/zstd/releases/download/v@V@/zstd-@V@.tar.gz	yes	packages/zstd/build
curl	scripts/10-build-packages.sh	CURL	sed:https://curl.se/download.html|s/.*curl-([0-9][0-9.]*)\.tar\.xz.*/\1/p	https://curl.se/download/curl-@V@.tar.xz	yes	packages/curl/build
git	scripts/10-build-packages.sh	GIT	sed:https://www.kernel.org/pub/software/scm/git/|s/.*git-([0-9][0-9.]*)\.tar\.xz.*/\1/p	https://www.kernel.org/pub/software/scm/git/git-@V@.tar.xz	yes	packages/git/build
util-linux	scripts/10-build-packages.sh	UTIL_LINUX	ghtags:util-linux/util-linux	https://www.kernel.org/pub/linux/utils/util-linux/v@MM@/util-linux-@V@.tar.xz	yes	packages/util-linux/build
e2fsprogs	scripts/10-build-packages.sh	E2FSPROGS	ghtags:tytso/e2fsprogs	https://www.kernel.org/pub/linux/kernel/people/tytso/e2fsprogs/v@V@/e2fsprogs-@V@.tar.gz	yes	packages/e2fsprogs/build
dosfstools	scripts/10-build-packages.sh	DOSFSTOOLS	github:dosfstools/dosfstools	https://github.com/dosfstools/dosfstools/releases/download/v@V@/dosfstools-@V@.tar.gz	yes	packages/dosfstools/build
gzip	scripts/10-build-packages.sh	GZIP	sed:https://ftp.gnu.org/gnu/gzip/|s/.*gzip-([0-9][0-9.]*)\.tar\.xz.*/\1/p	https://ftp.gnu.org/gnu/gzip/gzip-@V@.tar.xz	yes	packages/gzip/build
patch	scripts/10-build-packages.sh	PATCH	sed:https://ftp.gnu.org/gnu/patch/|s/.*patch-([0-9][0-9.]*)\.tar\.xz.*/\1/p	https://ftp.gnu.org/gnu/patch/patch-@V@.tar.xz	yes	packages/patch/build
diffutils	scripts/10-build-packages.sh	DIFFUTILS	sed:https://ftp.gnu.org/gnu/diffutils/|s/.*diffutils-([0-9][0-9.]*)\.tar\.xz.*/\1/p	https://ftp.gnu.org/gnu/diffutils/diffutils-@V@.tar.xz	yes	packages/diffutils/build
opendoas	scripts/10-build-packages.sh	OPENDOAS	github:Duncaen/OpenDoas	https://github.com/Duncaen/OpenDoas/releases/download/v@V@/opendoas-@V@.tar.xz	yes	packages/opendoas/build
kernel	scripts/02-build-kernel.sh	KERNEL	awk:https://www.kernel.org/releases.json|/latest_stable/ { f = 1 } f && /"version"/ { v = $2; gsub(/[^0-9.]/, "", v); print v; exit }	https://cdn.kernel.org/pub/linux/kernel/v@M@/linux-@V@.tar.xz	manual	-
musl	scripts/03-build-libc.sh	MUSL	sed:https://musl.libc.org/releases.html|s/.*musl-([0-9][0-9.]*)\.tar\.gz.*/\1/p	https://musl.libc.org/releases/musl-@V@.tar.gz	manual	-
limine	scripts/10-build-packages.sh	LIMINE	github:limine-bootloader/limine	https://github.com/limine-bootloader/limine/releases/download/v@V@/limine-@V@.tar.gz	manual	-
posixtestsuite	tests/posix-tests.sh	POSIX_TEST	none:n/a	n/a	manual	-
EOF
}

current_version() { # script var
    awk -v var="$2" '
        {
            line = $0
            sub(/^[ \t]+/, "", line)
            p = ": \"${" var "_VERSION:="
            if (index(line, p) == 1) {
                sub(/.*:=/, "", line)
                sub(/}.*/, "", line)
                print line
                exit
            }
        }' "$1"
}

set_pin() { # script var version sha
    awk -v var="$2" -v val="$3" -v sha="$4" '
        BEGIN {
            pv = ": \"${" var "_VERSION:="
            ps = ": \"${" var "_SHA256:="
        }
        {
            match($0, /^[ \t]*/)
            ind = substr($0, 1, RLENGTH)
            body = substr($0, RLENGTH + 1)
            if (index(body, pv) == 1) { print ind ": \"${" var "_VERSION:=" val "}\""; next }
            if (index(body, ps) == 1) { print ind ": \"${" var "_SHA256:=" sha "}\""; next }
            print
        }' "$1" >"$1.tmp" && cat "$1.tmp" >"$1" && rm -f "$1.tmp"
}

latest_version() { # source
    case $1 in
        ghtags:*)
            get "https://github.com/${1#ghtags:}/tags" |
                grep -o 'releases/tag/[^"/]*' |
                sed 's|.*tag/||;s/^v//' |
                grep '^[0-9][0-9.]*$' |
                sort -V | tail -n 1
            ;;
        awk:*)
            _spec=${1#awk:}
            _url=${_spec%%|*}
            _prog=${_spec#*|}
            get "${_url}" | awk "${_prog}"
            ;;
        github:*)
            _repo=${1#github:}
            _prefix=
            case ${_repo} in
                *\|*) _prefix=${_repo#*|}; _repo=${_repo%%|*} ;;
            esac
            _url=$(curl -fsSL -o /dev/null --max-time 20 -A "miniposix-core/1.0" \
                -w '%{url_effective}' "https://github.com/${_repo}/releases/latest" || true)
            case ${_url} in
                */tag/*)
                    _tag=${_url##*/tag/}
                    _tag=${_tag#"${_prefix}"}
                    printf '%s' "${_tag}" | sed 's/^v//'
                    ;;
                *) return 1 ;;
            esac
            ;;
        sed:*)
            _spec=${1#sed:}
            _url=${_spec%%|*}
            _prog=${_spec#*|}
            get "${_url}" | sed -n -E "${_prog}" | sort -V | tail -n 1
            ;;
        *)
            return 1
            ;;
    esac
}

tarball_url() { # template version
    _v=$1
    _mm=$(printf '%s' "${_v}" | sed 's/^\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/')
    _major=$(printf '%s' "${_v}" | sed 's/^\([0-9][0-9]*\).*/\1/')
    printf '%s' "$2" | sed "s/@V@/${_v}/g;s/@MM@/${_mm}/g;s/@M@/${_major}/g"
}

sync_package_dir() { # dir old-version new-version
    [ -d "$1" ] || return 0
    for _f in "$1"/*; do
        [ -f "${_f}" ] || continue
        grep -q -- "$2" "${_f}" 2>/dev/null || continue
        sed "s/$2/$3/g" "${_f}" >"${_f}.tmp" && cat "${_f}.tmp" >"${_f}"
        rm -f "${_f}.tmp"
    done
    [ -f "$1/sources" ] || return 0
    : >"$1/checksums.tmp"
    while IFS= read -r _url; do
        [ -n "${_url}" ] || continue
        _sha=$(sha256_of "${_url}" || true)
        if [ -z "${_sha}" ]; then
            warn "$1: cannot fetch ${_url}; checksums left incomplete"
            continue
        fi
        printf '%s  %s\n' "${_sha}" "${_url##*/}" >>"$1/checksums.tmp"
    done <"$1/sources"
    cat "$1/checksums.tmp" >"$1/checksums"
    rm -f "$1/checksums.tmp"
}

sha256_of() { # url
    _file="${WORK}/download"
    curl -fsSL --max-time 300 -o "${_file}" "$1" || return 1
    sha256sum "${_file}" | cut -d' ' -f1
    rm -f "${_file}"
}

# Print "name script var current latest tarball auto" for every catalogue entry.
resolve() {
    catalog >"${WORK}/catalog"
    while IFS='	' read -r name script var source tarball auto packages; do
        [ -n "${name}" ] || continue
        cur=$(current_version "${ROOT}/${script}" "${var}")
        lat=$(latest_version "${source}" || true)
        case ${lat} in
            '' | *[!0-9.]*) lat="?" ;;
        esac
        [ -n "${cur}" ] || cur="?"
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "${name}" "${script}" "${var}" "${cur}" "${lat:-?}" \
            "${tarball}" "${auto}" "${packages}"
    done <"${WORK}/catalog"
}

mode=${1:-check}
case ${mode} in
    list | catalog) shift || true ;;
    check | update) shift || true ;;
    *) die "usage: $0 [check|update|list] [component...]" ;;
esac

select_components() { # names...
    _wanted=" $* "
    while IFS='	' read -r name script var cur lat tarball auto packages; do
        [ -n "${name}" ] || continue
        if [ "$*" = "" ] || printf '%s' "${_wanted}" | grep -q " ${name} "; then
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "${name}" "${script}" "${var}" "${cur}" "${lat}" \
                "${tarball}" "${auto}" "${packages}"
        fi
    done
}

case ${mode} in
    catalog)
        printf '# name\tscript\tvariable\tlatest source\ttarball\tauto\tpackage recipes\n'
        catalog | select_components "$@"
        ;;
    list)
        resolve | select_components "$@" | cut -f 1-5
        ;;
    check)
        printf '%-16s %-8s %-8s %s\n' COMPONENT CURRENT LATEST MODE >&2
        resolve | select_components "$@" | while IFS='	' read -r name script var cur lat tarball auto packages; do
            [ "${lat}" = "?" ] && { printf '%-16s %-8s %-8s %s\n' "${name}" "${cur}" "?" "(lookup failed)" >&2; continue; }
            if [ "${cur}" != "${lat}" ]; then
                printf '%-16s %-8s %-8s %s\n' "${name}" "${cur}" "${lat}" "${auto}" >&2
            fi
        done
        echo "Run '$0 update' to bump the auto components." >&2
        ;;
    update)
        changed=0
        resolve | select_components "$@" >"${WORK}/table"
        while IFS='	' read -r name script var cur lat tarball auto packages; do
            [ -n "${name}" ] || continue
            if [ "${cur}" = "?" ] || [ "${lat}" = "?" ]; then
                warn "${name}: cannot determine the current or latest version; skipped"
                continue
            fi
            [ "${cur}" = "${lat}" ] && continue
            if [ "${auto}" != "yes" ]; then
                log "${name}: ${cur} -> ${lat} needs a manual update (local patches or coordinated change)"
                continue
            fi
            url=$(tarball_url "${lat}" "${tarball}")
            sha=$(sha256_of "${url}" || true)
            if [ -z "${sha}" ]; then
                warn "${name}: cannot download ${url}; skipped"
                continue
            fi
            log "${name}: ${cur} -> ${lat} (${sha})"
            set_pin "${ROOT}/${script}" "${var}" "${lat}" "${sha}"
            for entry in ${packages}; do
                [ -e "${ROOT}/${entry}" ] || continue
                if [ -d "${ROOT}/${entry}" ]; then
                    sync_package_dir "${ROOT}/${entry}" "${cur}" "${lat}"
                else
                    sync_package_dir "$(dirname "${ROOT}/${entry}")" "${cur}" "${lat}"
                fi
            done
            changed=$((changed + 1))
        done <"${WORK}/table"
        log "Updated ${changed} component(s)"
        ;;
esac
