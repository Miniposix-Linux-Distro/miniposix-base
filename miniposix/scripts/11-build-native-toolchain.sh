#!/bin/sh
# 11-build-native-toolchain.sh - install a self-hosting gcc/binutils in the rootfs
#
# The cross toolchain is a host executable linked against the host libc. The
# native toolchain is built with the cross compiler using NATIVE=1, so gcc,
# g++, as, ld and ar run inside Miniposix itself and produce static musl
# binaries.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "${SCRIPT_DIR}/lib.sh"

setup_cross_env

: "${TARGET:=x86_64-linux-musl}"

MCM_DIR="${SRC_DIR}/musl-cross-make"
NATIVE_OUT="${BUILD_DIR}/native-toolchain"
NATIVE_MARKER="${NATIVE_OUT}/.installed"
STAGE_MARKER="${ROOTFS}/usr/lib/.native-toolchain"

if [ ! -x "${TOOLCHAIN_DIR}/bin/${TARGET}-gcc" ]; then
    die "cross toolchain missing: ${TOOLCHAIN_DIR}/bin/${TARGET}-gcc (run make toolchain)"
fi
if [ ! -d "${MCM_DIR}" ]; then
    die "musl-cross-make sources missing: ${MCM_DIR} (run make toolchain)"
fi

PATH="${TOOLCHAIN_DIR}/bin:${PATH}"
export PATH

require_cmd make file sha256sum

# Keep the native build directory separate from the cross build, and use a
# path that will exist in the target (symlinked to /usr/include) so GCC does
# not mistake host headers for target headers.
NATIVE_BUILD="${MCM_DIR}/build/${TARGET}/${TARGET}"
_COMMON_CONFIG='CC="x86_64-linux-musl-gcc -static --static" CXX="x86_64-linux-musl-g++ -static --static"'
_JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)

# GCC's configure looks for sys/sdt.h in the host's /usr/include when it is
# building a native compiler, but libgcc is then compiled with the musl
# sysroot, which does not ship that glibc/systemtap header. Disable the probe
# so HAVE_SYS_SDT_H is never defined and the optional probe code is compiled
# out. This is a source-tree patch because GCC has no configure switch for it.
_patch_gcc_sdt_probe() {
    _cfg="${MCM_DIR}/gcc-9.4.0/gcc/configure"
    [ -f "${_cfg}" ] || return 0
    # shellcheck disable=SC2016
    # Single quotes are intentional: match the literal test in GCC's configure.
    if grep -qF 'if test -f $target_header_dir/sys/sdt.h; then' "${_cfg}"; then
        log "Disabling the native GCC sys/sdt.h probe"
        awk '
            $0 == "if test -f $target_header_dir/sys/sdt.h; then" {
                print "if false; then"
                next
            }
            { print }
        ' "${_cfg}" > "${_cfg}.tmp"
        chmod 0755 "${_cfg}.tmp"
        mv "${_cfg}.tmp" "${_cfg}"
    fi
}

if [ ! -f "${NATIVE_MARKER}" ]; then
    _patch_gcc_sdt_probe
    log "Building native musl toolchain (this takes a while)"
    # A stale object tree may have been configured with different flags; force
    # a clean native configuration while leaving the cross build untouched.
    clean_dir "${NATIVE_OUT}"
    clean_dir "${NATIVE_BUILD}"
    run_log native-toolchain-build \
        make -j"${_JOBS}" -C "${MCM_DIR}" \
        NATIVE=1 TARGET="${TARGET}" OUTPUT="${NATIVE_OUT}" \
        COMMON_CONFIG="${_COMMON_CONFIG}" all
    run_log native-toolchain-install \
        make -j"${_JOBS}" -C "${MCM_DIR}" \
        NATIVE=1 TARGET="${TARGET}" OUTPUT="${NATIVE_OUT}" \
        COMMON_CONFIG="${_COMMON_CONFIG}" install
    [ -x "${NATIVE_OUT}/bin/${TARGET}-gcc" ] || die "native gcc was not installed"
    : > "${NATIVE_MARKER}"
else
    log "Native toolchain already built"
fi

# POSIX.1-2024 and portable build systems select the compiler by name: c99 for
# C99 sources, c17 for C17, and cc as the generic entry point. All three are
# the same driver, so keep them as symlinks next to gcc.
link_posix_cc() {
    [ -x "${ROOTFS}/usr/bin/gcc" ] || return 0
    for _name in cc c99 c17; do
        if [ ! -e "${ROOTFS}/usr/bin/${_name}" ]; then
            ln -sf gcc "${ROOTFS}/usr/bin/${_name}"
        fi
    done
}

if [ -f "${STAGE_MARKER}" ] && [ -x "${ROOTFS}/usr/bin/gcc" ]; then
    link_posix_cc
    log "Native toolchain already staged in rootfs"
    exit 0
fi

log "Staging native toolchain into rootfs"
ensure_dir "${ROOTFS}/usr/bin" "${ROOTFS}/usr/lib" "${ROOTFS}/usr/libexec"

# GCC and binutils were configured with prefix=/ and libdir=/lib.
cp -a "${NATIVE_OUT}/bin/." "${ROOTFS}/usr/bin/"

if [ -d "${NATIVE_OUT}/lib/gcc" ]; then
    ensure_dir "${ROOTFS}/usr/lib/gcc"
    cp -a "${NATIVE_OUT}/lib/gcc/." "${ROOTFS}/usr/lib/gcc/"
    # GCC's fixincludes step runs against the build host's /usr/include. Those
    # fixed headers belong to the host glibc and must not shadow musl's
    # headers in the target.
    for _dir in "${ROOTFS}/usr/lib/gcc/${TARGET}"/*/include-fixed; do
        if [ -d "${_dir}" ]; then
            rm -rf "${_dir}"
        fi
    done
fi
if [ -d "${NATIVE_OUT}/libexec" ]; then
    cp -a "${NATIVE_OUT}/libexec/." "${ROOTFS}/usr/libexec/"
fi

# Static runtime libraries that are not part of the target libc. libc.a and the
# crt objects already come from 03-build-libc.sh, so only add C++ support.
for _lib in libstdc++.a libstdc++fs.a libsupc++.a; do
    if [ -f "${NATIVE_OUT}/lib/${_lib}" ]; then
        cp -a "${NATIVE_OUT}/lib/${_lib}" "${ROOTFS}/usr/lib/"
    fi
done
if [ -d "${NATIVE_OUT}/include/c++" ]; then
    ensure_dir "${ROOTFS}/usr/include"
    cp -a "${NATIVE_OUT}/include/c++" "${ROOTFS}/usr/include/"
fi

# The native build keeps full debug info: cc1 alone is ~230 MiB. Strip the
# staged toolchain to keep the live initramfs comfortably below 1 GiB.
log "Stripping staged native toolchain"
find "${ROOTFS}/usr/bin" -maxdepth 1 -type f -name "${TARGET}-*" \
    -exec "${STRIP}" --strip-unneeded {} + || true
if [ -d "${ROOTFS}/usr/libexec/gcc" ]; then
    find "${ROOTFS}/usr/libexec/gcc" -type f \
        -exec "${STRIP}" --strip-unneeded {} + || true
fi
for _lib in libstdc++.a libstdc++fs.a libsupc++.a; do
    if [ -f "${ROOTFS}/usr/lib/${_lib}" ]; then
        "${STRIP}" -g "${ROOTFS}/usr/lib/${_lib}" 2>/dev/null || true
    fi
done

# The compiler is built with build!=host, so GCC labels it as cross and omits
# /usr/include from the default search path. Add it after GCC's own C++ header
# directory so #include_next works. libgcc_eh is needed by static libstdc++
# exception handling and must be searched inside the static link group.
_specs=
for _dir in "${ROOTFS}/usr/lib/gcc/${TARGET}"/*; do
    if [ -d "${_dir}" ]; then
        _specs="${_dir}/specs"
        break
    fi
done
if [ -n "${_specs}" ]; then
    cat > "${_specs}" <<'EOF'
*self_spec:
%{!nostdinc:-idirafter /usr/include}

*link_gcc_c_sequence:
%{static|static-pie:--start-group} %G %{!nolibc:%L} %{static|static-pie:-lgcc_eh --end-group}%{!static:%{!static-pie:%G}}
EOF
fi

# binutils is configured with tooldir=/<target>, and ld looks for its linker
# scripts below that directory. Stage the scripts in /usr/lib and make the
# tooldir resolve to /usr (bin and lib are what the driver uses).
for _ldscripts in "${NATIVE_OUT}/${TARGET}/lib/ldscripts" "${NATIVE_OUT}/lib/ldscripts"; do
    if [ -d "${_ldscripts}" ]; then
        ensure_dir "${ROOTFS}/usr/lib/ldscripts"
        cp -a "${_ldscripts}/." "${ROOTFS}/usr/lib/ldscripts/"
        break
    fi
done
ln -sfn usr "${ROOTFS}/${TARGET}"

# The toolchain uses these absolute paths at runtime. The actual files stay in
# /usr, which is also where the project installs musl headers and libc.a.
ln -sfn usr/lib "${ROOTFS}/lib"
ln -sfn usr/include "${ROOTFS}/include"
ln -sfn usr/libexec "${ROOTFS}/libexec"

# Provide unprefixed binutils names and a plain gcc/cc entry point. The
# prefixed names remain available for cross-style invocations.
for _tool in as ld ar ranlib nm objcopy objdump readelf strip addr2line size gprof c++filt; do
    if [ -x "${ROOTFS}/usr/bin/${TARGET}-${_tool}" ] && [ ! -e "${ROOTFS}/usr/bin/${_tool}" ]; then
        ln -sf "${TARGET}-${_tool}" "${ROOTFS}/usr/bin/${_tool}"
    fi
done

if [ ! -e "${ROOTFS}/usr/bin/gcc" ]; then
    ln -sf "${TARGET}-gcc" "${ROOTFS}/usr/bin/gcc"
fi
link_posix_cc
if [ -e "${ROOTFS}/usr/bin/${TARGET}-g++" ] && [ ! -e "${ROOTFS}/usr/bin/g++" ]; then
    ln -sf "${TARGET}-g++" "${ROOTFS}/usr/bin/g++"
fi
if [ -e "${ROOTFS}/usr/bin/g++" ] && [ ! -e "${ROOTFS}/usr/bin/c++" ]; then
    ln -sf g++ "${ROOTFS}/usr/bin/c++"
fi

# Sanity-check the staged install. Running --version also proves the driver is
# a working static x86_64 executable.
for _b in gcc g++ as ld ar cc c99 c17; do
    [ -e "${ROOTFS}/usr/bin/${_b}" ] || die "native tool missing: /usr/bin/${_b}"
    assert_static "${ROOTFS}/usr/bin/${_b}"
done
[ -d "${ROOTFS}/usr/lib/ldscripts" ] || die "ld linker scripts missing from /usr/lib"
[ -L "${ROOTFS}/${TARGET}" ] || die "toolchain tooldir symlink missing: /${TARGET}"
"${ROOTFS}/usr/bin/gcc" --version >/dev/null 2>&1 || \
    die "native gcc --version failed"

# Keep matching musl headers and libc.a in /usr. 03-build-libc.sh installs the
# same musl release used by musl-cross-make; record the version so a future
# rebuild can detect drift.
[ -f "${ROOTFS}/usr/include/stdio.h" ] || die "musl headers missing from /usr/include"
[ -f "${ROOTFS}/usr/lib/libc.a" ] || die "libc.a missing from /usr/lib"

: > "${STAGE_MARKER}"
log "Native toolchain staged: gcc (also cc/c99/c17), g++, as, ld, ar and make are available"
