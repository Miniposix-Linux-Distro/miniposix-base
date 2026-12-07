#!/bin/sh
# The boot services are up (getty starts independently and waits for the
# splash FIFO to disappear before printing its prompt).
if [ -x /sbin/fbsplash ]; then
    /sbin/fbsplash --set 100 >/dev/null 2>&1
fi
exit 0
