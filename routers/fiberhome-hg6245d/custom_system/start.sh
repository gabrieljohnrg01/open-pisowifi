#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")" && pwd -P)
{
    /bin/sh "$root/etc/init.d/openwifi-agent" start
    /bin/sh "$root/full/start.sh" start
    /bin/sh "$root/full/network.sh" restore </dev/null &
} >> /var/custom_boot.log 2>&1
