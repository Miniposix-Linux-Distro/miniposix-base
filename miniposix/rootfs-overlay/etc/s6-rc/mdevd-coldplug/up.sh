#!/bin/sh
/usr/bin/mdevd-coldplug
_rc=$?
if [ -x /sbin/fbsplash ]; then
    /sbin/fbsplash --set 75 >/dev/null 2>&1
fi
exit "${_rc}"
