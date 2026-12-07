#!/bin/sh
# posix-suite-run.sh - run the built Open POSIX Test Suite without make
#
# The upstream Makefile is GNU make specific (`$(shell ...)`, `:=`), and the
# distro ships bmake, so the suite cannot be driven by make inside the guest.
# This runner reproduces the two run rules of the Makefile (compiled tests and
# shell tests) and writes the same logfile lines, so the summary in
# tests/posix-tests.sh works unchanged.
#
# usage: posix-suite-run.sh SUITE_DIR TEST_LIST LOGFILE TIMEOUT
set -eu

suite=$1
list=$2
log=$3
limit=$4

[ -d "${suite}" ] || {
    echo "no suite directory: ${suite}" >&2
    exit 1
}
suite=$(CDPATH='' cd -- "${suite}" && pwd)
[ -f "${list}" ] || {
    echo "no test list: ${list}" >&2
    exit 1
}
[ -x "${suite}/tmo" ] || {
    echo "no timeout helper: ${suite}/tmo" >&2
    exit 1
}

cd "${suite}"
: >"${log}"

while IFS= read -r entry; do
    [ -n "${entry}" ] || continue
    test=${entry#./}
    # locate-test maps shell tests to NAME.test as well; the Makefile runs the
    # matching NAME.sh through the shell.
    shell_test=${test%.test}.sh
    comp="${log}.$$"
    is_shell=0
    rc=0
    if [ -f "${test}" ]; then
        "${suite}/tmo" "${limit}" "${test}" >"${comp}" 2>&1 || rc=$?
    elif [ -f "${shell_test}" ]; then
        is_shell=1
        "${suite}/tmo" "${limit}" /bin/sh "${shell_test}" >"${comp}" 2>&1 || rc=$?
    else
        continue
    fi

    name=${test%.test}
    if [ "${rc}" -eq 0 ]; then
        printf '%s: execution: PASS\n' "${name}" >>"${log}"
    else
        msg=FAILED
        if [ "${is_shell}" -eq 0 ]; then
            case ${rc} in
                1) msg=FAILED ;;
                2) msg=UNRESOLVED ;;
                4) msg=UNSUPPORTED ;;
                5) msg=UNTESTED ;;
                142) msg=HUNG ;;
                *) [ "${rc}" -gt 5 ] && msg=INTERRUPTED ;;
            esac
        fi
        {
            printf '%s: execution: %s: Output: \n' "${name}" "${msg}"
            cat "${comp}"
        } >>"${log}"
        printf '%s: execution: %s \n' "${name}" "${msg}" >>"${log}"
        printf '%s: %s\n' "${name}" "${msg}" >&2
    fi
    rm -f "${comp}"
done <"${list}"
