#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
state=/var/run/openwifi-uplink
binary=$here/busybox-armel
pidfile=$state/client.pid
selected=$state/port
umask 077
mkdir -p "$state"
exec 9>"$state/service.lock"
flock -x 9
running() {
    [ -r "$pidfile" ] || return 1
    IFS= read -r pid < "$pidfile" || return 1
    case "$pid" in ''|*[!0-9]*|0|1) return 1;; esac
    [ "$(readlink "/proc/$pid/exe" 2>/dev/null)" = "$binary" ] &&
        tr '\000' '\n' < "/proc/$pid/cmdline" | grep -qx udhcpc
}
select_port() {
    case "$1" in
        lan1) iface=eth0.0; physical=eth0;;
        lan2) iface=eth1.0; physical=eth1;;
        *) echo 'Select lan1 or lan2.' >&2; exit 2;;
    esac
}
recorded=
if [ -r "$selected" ]; then IFS= read -r recorded < "$selected" || exit 1; fi
case "${1:-status}" in
    start)
        port=${2:-}
        select_port "$port"
        if running; then
            [ "$recorded" = "$port" ] || { echo 'Stop the existing uplink first.' >&2; exit 1; }
            echo "$port DHCP client running (PID $pid)"; exit
        fi
        if [ -n "$recorded" ] && [ "$recorded" != "$port" ]; then echo 'Restore the previously selected port before switching uplinks.' >&2; exit 1; fi
        [ -d "/sys/class/net/$iface" ] || exit 1
        [ -z "$(ip -4 addr show dev "$iface" | grep 'inet ')" ] || { echo 'Selected uplink already has an IP address.' >&2; exit 1; }
        [ -z "$(ip -4 route show default)" ] || { echo 'A default route already exists.' >&2; exit 1; }
        printf '%s\n' "$port" > "$selected"
        if [ -e "/sys/class/net/br0/brif/$iface" ]; then brctl delif br0 "$iface"; fi
        ip link set "$iface" up
        printf '0\n' > "$state/online"
        : > "$state/enabled"
        "$binary" udhcpc -i "$iface" -f -t 5 -T 3 -A 10 -s "$here/uplink-event.sh" -p "$pidfile" 9>&- </dev/null >> "$state/client.log" 2>&1 &
        pid=$!
        printf '%s\n' "$pid" > "$pidfile"
        echo "$port DHCP client started (PID $pid)"
        ;;
    status)
        [ -n "$recorded" ] || { echo 'No uplink selected.'; exit; }
        select_port "$recorded"
        if running; then echo "$recorded DHCP client running (PID $pid)"; else echo "$recorded DHCP client stopped"; fi
        [ ! -r "$state/lease" ] || cat "$state/lease"
        ip -4 addr show dev "$iface"
        ip -4 route show default
        [ ! -r "$state/online" ] || printf 'Internet check: %s\n' "$(cat "$state/online")"
        ;;
    stop)
        [ -n "$recorded" ] || exit 0
        rm -f "$state/enabled"
        if running; then kill "$pid"; fi
        "$here/uplink-event.sh" deconfig
        rm -f "$pidfile"
        echo "$recorded DHCP client stopped; port remains isolated."
        ;;
    restore-lan)
        [ -n "$recorded" ] || exit 0
        select_port "$recorded"
        if running; then echo 'Stop the DHCP client first.' >&2; exit 1; fi
        [ "$(cat "/sys/class/net/$physical/carrier")" = 0 ] || { echo 'Disconnect the upstream cable first.' >&2; exit 1; }
        [ -z "$(ip -4 addr show dev "$iface" | grep 'inet ')" ] || { echo 'Selected uplink still has an address.' >&2; exit 1; }
        if [ ! -e "/sys/class/net/br0/brif/$iface" ]; then brctl addif br0 "$iface"; fi
        rm -f "$selected"
        echo "$recorded restored to the LAN bridge."
        ;;
    *) echo 'Usage: uplink.sh start {lan1|lan2}, or status|stop|restore-lan' >&2; exit 2;;
esac
