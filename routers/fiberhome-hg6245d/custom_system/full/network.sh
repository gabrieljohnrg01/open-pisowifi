#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")" && pwd -P)
uplink="$root/usr/lib/openwifi/uplink/uplink.sh"
guest="$root/usr/lib/openwifi/uplink/guest-policy.sh"
service="$root/start.sh"
profile="$("$service" data-dir)/network.profile"

start_network() {
    port=$1; shift
    case "$port" in lan1) device=eth0.0;; lan2) device=eth1.0;; *) exit 2;; esac
    "$uplink" start "$port"
    count=0
    while ! ip -4 route show default | grep -q "dev $device"; do
        count=$((count+1))
        [ "$count" -lt 30 ] || { echo 'Waiting for upstream DHCP; retry start after the link comes up.' >&2; exit 1; }
        sleep 1
    done
    if [ -f /var/run/openwifi-guest/ready ]; then
        [ "$(cat /var/run/openwifi-guest/members)" = "$*" ] && [ "$(cat /var/run/openwifi-guest/uplink)" = "$device" ] || { echo 'Stop the active guest profile before changing it.' >&2; exit 1; }
    else
        "$guest" start "$@"
    fi
    if ! /bin/sh -c '. "$1"; . "$2"; shaping_init' sh "$root/usr/lib/openwifi/firewall.sh" "$root/usr/lib/openwifi/shaping.sh"; then
        echo 'Bandwidth limiting is unavailable; timed access can still be tested.'
    fi
    management=$(ip -4 addr show dev br0 | awk '$1=="inet" {split($2, a, "/"); print a[1]; exit}')
    [ -n "$management" ] || exit 1
    "$service" stop
    OPENWIFI_BIND="$management" "$service" start
    if ! "$service" guest-start || ! "$service" coinbox-start || ! "$service" worker-start; then
        "$service" coinbox-stop || true
        "$service" guest-stop || true
        "$guest" stop || true
        exit 1
    fi
    echo 'Guest portal and session enforcement started.'
}
case "${1:-status}" in
    start|enable)
        action=$1; shift
        if [ "$#" -eq 0 ]; then
            . "$root/etc/openwifi/uplink.conf"
            set -- "$OPENWIFI_UPLINK_PORT" $OPENWIFI_GUEST_MEMBERS
        fi
        [ "$#" -ge 2 ] || { echo 'Specify uplink port and at least one guest interface.' >&2; exit 2; }
        start_network "$@"
        if [ "$action" = enable ]; then
            umask 077
            printf '%s\n' "$*" > "$profile.tmp"
            mv "$profile.tmp" "$profile"
            echo 'Network profile saved for startup.'
        fi
        ;;
    restore)
        if [ -r "$profile" ]; then
            read -r port members < "$profile" || exit 1
        else
            port=lan1
            members="wl0 wl1"
            # Wait up to 45s on first boot for vendor bridge & Wi-Fi interfaces
            _w=0
            while [ "$_w" -lt 45 ]; do
                if [ -e /sys/class/net/br0/brif/wl0 ] && [ -e /sys/class/net/br0/brif/wl1 ]; then break; fi
                _w=$((_w + 1))
                sleep 1
            done
        fi
        start_network "$port" $members
        ;;
    status) "$uplink" status; "$guest" status; "$service" guest-status;;
    stop|disable)
        [ "$1" != disable ] || rm -f "$profile"
        "$service" worker-stop
        "$service" coinbox-stop
        "$service" guest-stop
        if [ -d /var/run/openwifi-guest ]; then "$guest" stop; fi
        "$uplink" stop
        ;;
    *) echo 'Usage: network.sh start|enable PORT GUEST_INTERFACE...; restore|status|stop|disable' >&2; exit 2;;
esac
