#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")" && pwd -P)
. "$root/etc/openwifi/uplink.conf"
if [ "${1:-status}" = start ] && [ "$#" -eq 1 ]; then set -- start "$OPENWIFI_UPLINK_PORT"; fi
exec "$root/usr/lib/openwifi/uplink/uplink.sh" "$@"
