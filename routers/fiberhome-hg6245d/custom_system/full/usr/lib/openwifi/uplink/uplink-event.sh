#!/bin/sh
set -eu
state=/var/run/openwifi-uplink
fullstate=/var/run/openwifi-rp2725-full
here=$(cd "$(dirname "$0")" && pwd -P)
[ -r "$state/port" ] || exit 1
IFS= read -r port < "$state/port" || exit 1
case "$port" in lan1) iface=eth0.0;; lan2) iface=eth1.0;; *) exit 1;; esac
umask 077
mkdir -p "$state"
exec 8>"$state/event.lock"
flock -x 8

online() {
    printf '%s\n' "$1" > "$state/online"
    if [ -d "$fullstate" ]; then printf '%s\n' "$1" > "$fullstate/wan.online"; fi
}
remove_lease() {
    if [ -r "$state/lease" ]; then
        old_ip=$(sed -n 's/^IP=//p' "$state/lease")
        old_gateway=$(sed -n 's/^GATEWAY=//p' "$state/lease")
        old_prefix=$(sed -n 's/^PREFIX=//p' "$state/lease")
        if [ -n "$old_ip" ] && [ -n "$old_gateway" ]; then
            ip -4 route del default via "$old_gateway" dev "$iface" metric 200 2>/dev/null || true
            ip -4 addr del "$old_ip/${old_prefix:-24}" dev "$iface" 2>/dev/null || true
        fi
        rm -f "$state/lease"
    fi
    online 0
}
case "$1" in
    deconfig|nak) remove_lease; exit;;
    bound|renew) ;;
    *) exit;;
esac
[ -f "$state/enabled" ] || exit 0
[ "${interface:-}" = "$iface" ] || exit 1
set -- ${router:-}
gateway=${1:-}
lan=$(ip -4 addr show dev br0 | awk '$1=="inet" {printf "%s%s", sep, $2; sep=" "}')
if ! prefix=$(awk -v ip="${ip:-}" -v mask="${subnet:-}" -v gateway="$gateway" -v lan="$lan" -f "$here/ipv4-lease.awk"); then
    echo 'DHCP lease is invalid or overlaps the hotspot LAN.'
    remove_lease
    exit 1
fi
if [ -r "$state/lease" ] && grep -qx "IP=$ip" "$state/lease" && grep -qx "GATEWAY=$gateway" "$state/lease" && grep -qx "PREFIX=$prefix" "$state/lease" && ip -4 addr show dev "$iface" | grep -q "inet $ip/$prefix" && ip -4 route show default | grep -q "via $gateway dev $iface"; then
    :
else
    remove_lease
    if [ -n "$(ip -4 route show default)" ]; then echo 'Another default route exists; keeping it'; exit 1; fi
    ip addr add "$ip/$prefix" dev "$iface"
    if ! ip route add default via "$gateway" dev "$iface" metric 200; then ip addr del "$ip/$prefix" dev "$iface"; exit 1; fi
    printf 'IP=%s\nPREFIX=%s\nGATEWAY=%s\nDNS=%s\n' "$ip" "$prefix" "$gateway" "${dns:-}" > "$state/lease.tmp"
    mv "$state/lease.tmp" "$state/lease"
    # Ensure router-local DNS (for curl/licensing/NTP) works even if vendor resolv.conf is empty
    _rc="/etc/resolv.conf"
    [ -L "$_rc" ] && _rc="$(readlink -f "$_rc" 2>/dev/null || echo "$_rc")"
    if [ -w "$_rc" ] || [ -w "$(dirname "$_rc")" ]; then
        {
            for _d in ${dns:-} "$gateway" 1.1.1.1 8.8.8.8; do
                case "$_d" in ''|*[!0-9.]*) continue;; esac
                printf 'nameserver %s\n' "$_d"
            done
        } > "${_rc}.opw" 2>/dev/null && mv "${_rc}.opw" "$_rc" 2>/dev/null || rm -f "${_rc}.opw"
    fi
    # Sync router clock in background so TLS certificates & license expiry checks succeed
    if [ "$(date +%s)" -lt 1704067200 ] && [ -x "$here/busybox-armel" ]; then
        ("$here/busybox-armel" ntpd -n -q -p pool.ntp.org -p time.cloudflare.com >/dev/null 2>&1 || true) </dev/null >/dev/null 2>&1 &
    fi
fi
if ping -c 1 -W 2 -I "$iface" 1.1.1.1 >/dev/null 2>&1; then online 1; else online 0; fi
printf '%s lease %s via %s, Internet check %s\n' "$port" "$ip" "$gateway" "$(cat "$state/online")"
