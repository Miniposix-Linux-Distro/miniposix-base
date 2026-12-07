#!/bin/sh
# devtmpfs hands device nodes to userspace as 0600 and mdevd only adjusts the
# nodes it receives an event for. Programs such as git open /dev/null O_RDWR,
# so the standard device modes are applied once mdevd is up.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
for _node in null zero full random urandom tty ptmx fuse; do
    [ -e "/dev/${_node}" ] || continue
    chmod 0666 "/dev/${_node}"
done
[ -e /dev/console ] && chmod 0600 /dev/console || true
if [ -x /sbin/fbsplash ]; then
    /sbin/fbsplash --set 50 >/dev/null 2>&1
fi
exit 0
