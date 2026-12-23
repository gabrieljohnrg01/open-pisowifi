#!/bin/sh
# Managed guest network. The selected guest interfaces move to a dedicated bridge.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
state=/var/run/openwifi-guest
bridge=br-opw
subnet=10.0.0.0/24
address=10.0.0.1
portal_port=8790
umask 077

load_state() {
    [ -r "$state/members" ] && [ -r "$state/uplink" ] || { echo 'Guest test not configured.' >&2; exit 1; }
    members=$(cat "$state/members")
    IFS= read -r uplink < "$state/uplink"
    for member in $members; do
        case "$member" in wl0|wl0.1|wl1|wl1.1|eth1.0|eth2.0|eth3.0) ;; *) exit 1;; esac
    done
    case "$uplink" in eth0.0|eth1.0) ;; *) exit 1;; esac
}

cleanup() {
    set +e
    rm -f "$state/ready"
    if [ -r "$state/dhcp.pid" ]; then
        read -r pid < "$state/dhcp.pid"
        case "$pid" in ''|*[!0-9]*|0|1) ;; *)
            if [ "$(readlink "/proc/$pid/exe" 2>/dev/null)" = "$here/busybox-armel" ]; then kill "$pid"; fi;; esac
    fi
    if [ -r "$state/dns.pid" ]; then
        read -r pid < "$state/dns.pid"
        case "$pid" in ''|*[!0-9]*|0|1) ;; *) kill "$pid" 2>/dev/null || true;; esac
    fi
    if [ -r "$state/forwarding" ]; then cat "$state/forwarding" > /proc/sys/net/ipv4/ip_forward; fi
    iptables -D INPUT -i "$bridge" -j OPWR_LOCAL 2>/dev/null
    iptables -D FORWARD -i "$bridge" -j OPWR_OUT 2>/dev/null
    iptables -D FORWARD -o "$bridge" -j OPWR_IN 2>/dev/null
    iptables -t nat -D PREROUTING -i "$bridge" -d "$address" -p tcp --dport 80 -j REDIRECT --to-ports "$portal_port" 2>/dev/null
    iptables -t nat -D PREROUTING -i "$bridge" -p tcp --dport 80 -j OPWR_REDIRECT 2>/dev/null
    iptables -t nat -D PREROUTING -i "$bridge" -p udp --dport 53 -j OPWR_DNS 2>/dev/null
    iptables -t nat -D POSTROUTING -s "$subnet" -o "$uplink" -j OPWR_POST 2>/dev/null
    ip6tables -D INPUT -i "$bridge" -j OPWR6_DROP 2>/dev/null
    ip6tables -D FORWARD -i "$bridge" -j OPWR6_DROP 2>/dev/null
    ip6tables -D FORWARD -o "$bridge" -j OPWR6_DROP 2>/dev/null
    for chain in OPWR_LOCAL OPWR_OUT OPWR_IN; do iptables -F "$chain" 2>/dev/null; iptables -X "$chain" 2>/dev/null; done
    for chain in OPWR_REDIRECT OPWR_DNS OPWR_POST; do iptables -t nat -F "$chain" 2>/dev/null; iptables -t nat -X "$chain" 2>/dev/null; done
    ip6tables -F OPWR6_DROP 2>/dev/null; ip6tables -X OPWR6_DROP 2>/dev/null
    for member in $members; do
        if [ -e "/sys/class/net/$bridge/brif/$member" ]; then brctl delif "$bridge" "$member"; fi
        if [ ! -e "/sys/class/net/br0/brif/$member" ]; then brctl addif br0 "$member"; fi
    done
    if [ -d "/sys/class/net/$bridge" ]; then ip link set "$bridge" down; brctl delbr "$bridge"; fi
    rm -f "$state/dhcp.pid" "$state/dns.pid" "$state/leases" "$state/udhcpd.conf" "$state/dhcp.log" "$state/forwarding" "$state/members" "$state/uplink" "$state/dns" "$state/ready" "$state/shaping.ready" "$state/local-upgrade"
    rm -f "$state/auth/"*
    rmdir "$state/auth" 2>/dev/null
    rmdir "$state" 2>/dev/null
    set -e
}

case "${1:-status}" in
    start)
        shift
        [ "$#" -gt 0 ] || { echo 'Provide at least one guest interface.' >&2; exit 2; }
        members="$*"
        for member in "$@"; do
            case "$member" in wl0|wl0.1|wl1|wl1.1|eth1.0|eth2.0|eth3.0) ;; *) echo 'Invalid guest interface.' >&2; exit 2;; esac
            [ -e "/sys/class/net/br0/brif/$member" ] || { echo "$member is not a member of br0." >&2; exit 1; }
        done
        [ ! -d "$state" ] && [ ! -d "/sys/class/net/$bridge" ] || { echo 'Guest test already exists; stop it first.' >&2; exit 1; }
        uplink=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}')
        dns=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<NF;i++) if($i=="via") print $(i+1)}')
        if [ -z "$uplink" ] && [ -r /var/run/openwifi-uplink/port ]; then
            IFS= read -r _p < /var/run/openwifi-uplink/port || _p=
            case "$_p" in lan1) uplink=eth0.0;; lan2) uplink=eth1.0;; esac
        fi
        case "$uplink" in eth0.0|eth1.0) ;; *) uplink=eth0.0;; esac
        case "$dns" in ''|*[!0-9.]*) dns=8.8.8.8;; esac
        existing=$(ip -4 addr show | awk '$1=="inet" {printf "%s%s", sep, $2; sep=" "}')
        awk -v ip=10.0.0.2 -v mask=255.255.255.0 -v gateway=10.0.0.1 -v lan="$existing" -f "$here/ipv4-lease.awk" >/dev/null || { echo 'Guest network overlaps an existing interface.' >&2; exit 1; }
        for chain in OPWR_LOCAL OPWR_OUT OPWR_IN; do if iptables -S "$chain" >/dev/null 2>&1; then exit 1; fi; done
        for chain in OPWR_REDIRECT OPWR_DNS OPWR_POST; do if iptables -t nat -S "$chain" >/dev/null 2>&1; then exit 1; fi; done
        if ip6tables -S OPWR6_DROP >/dev/null 2>&1; then exit 1; fi
        mkdir "$state"
        printf '%s\n' "$members" > "$state/members"
        mkdir "$state/auth"
        printf '%s\n' "$uplink" > "$state/uplink"
        printf '%s\n' "$dns" > "$state/dns"
        cat /proc/sys/net/ipv4/ip_forward > "$state/forwarding"
        trap cleanup EXIT
        # Guest forwarding is denied by default, except DNS to the upstream resolver.
        iptables -N OPWR_OUT
        iptables -A OPWR_OUT -o "$uplink" -p udp --dport 53 -j ACCEPT
        iptables -A OPWR_OUT -o "$uplink" -p tcp --dport 53 -j ACCEPT
        iptables -A OPWR_OUT -j DROP
        iptables -N OPWR_IN
        iptables -A OPWR_IN -i "$uplink" -p udp --sport 53 -m state --state ESTABLISHED -j ACCEPT
        iptables -A OPWR_IN -i "$uplink" -p tcp --sport 53 -m state --state ESTABLISHED -j ACCEPT
        iptables -A OPWR_IN -j DROP
        iptables -N OPWR_LOCAL
        iptables -A OPWR_LOCAL -p udp --dport 67 -j ACCEPT
        iptables -A OPWR_LOCAL -d "$address" -p tcp --dport "$portal_port" -j ACCEPT
        iptables -A OPWR_LOCAL -d "$address" -p tcp --dport 9000 -j ACCEPT
        iptables -A OPWR_LOCAL -d "$address" -p udp --dport 5353 -j ACCEPT
        iptables -A OPWR_LOCAL -d "$address" -p icmp --icmp-type echo-request -j ACCEPT
        iptables -A OPWR_LOCAL -j DROP
        iptables -I FORWARD 1 -i "$bridge" -j OPWR_OUT
        iptables -I FORWARD 1 -o "$bridge" -j OPWR_IN
        iptables -I INPUT 1 -i "$bridge" -j OPWR_LOCAL
        ip6tables -N OPWR6_DROP
        ip6tables -A OPWR6_DROP -j DROP
        ip6tables -I FORWARD 1 -i "$bridge" -j OPWR6_DROP
        ip6tables -I FORWARD 1 -o "$bridge" -j OPWR6_DROP
        ip6tables -I INPUT 1 -i "$bridge" -j OPWR6_DROP
        iptables -t nat -N OPWR_POST
        iptables -t nat -A OPWR_POST -j MASQUERADE
        iptables -t nat -I POSTROUTING 1 -s "$subnet" -o "$uplink" -j OPWR_POST
        iptables -t nat -N OPWR_REDIRECT
        iptables -t nat -A OPWR_REDIRECT -p tcp -j REDIRECT --to-ports "$portal_port"
        iptables -t nat -I PREROUTING 1 -i "$bridge" -p tcp --dport 80 -j OPWR_REDIRECT
        iptables -t nat -I PREROUTING 1 -i "$bridge" -d "$address" -p tcp --dport 80 -j REDIRECT --to-ports "$portal_port"
        iptables -t nat -N OPWR_DNS
        iptables -t nat -A OPWR_DNS -p udp -j REDIRECT --to-ports 5353
        iptables -t nat -I PREROUTING 1 -i "$bridge" -p udp --dport 53 -j OPWR_DNS
        brctl addbr "$bridge"
        ip addr add "$address/24" dev "$bridge"
        ip link set "$bridge" up
        for member in $members; do
            brctl delif br0 "$member"
            brctl addif "$bridge" "$member"
        done
        : > "$state/leases"
        cat > "$state/udhcpd.conf" <<EOF
start 10.0.0.10
end 10.0.0.240
interface $bridge
option subnet 255.255.255.0
option router $address
option dns $dns
option 0x72 687474703a2f2f31302e302e302e312f6367692d62696e2f636170706f7274
option lease 600
lease_file $state/leases
pidfile $state/dhcp.pid
EOF
        "$here/busybox-armel" udhcpd -f "$state/udhcpd.conf" </dev/null > "$state/dhcp.log" 2>&1 &
        pid=$!
        printf '%s\n' "$pid" > "$state/dhcp.pid"
        if [ -x "$here/captive-dns-armv7" ]; then
            "$here/captive-dns-armv7" "$address" 5353 "$address" </dev/null >/dev/null 2>&1 &
            printf '%s\n' "$!" > "$state/dns.pid"
        fi
        sleep 1
        kill -0 "$pid"
        printf '1\n' > /proc/sys/net/ipv4/ip_forward
        for _rp in /proc/sys/net/ipv4/conf/all/rp_filter /proc/sys/net/ipv4/conf/default/rp_filter "/proc/sys/net/ipv4/conf/$bridge/rp_filter" "/proc/sys/net/ipv4/conf/$uplink/rp_filter"; do
            [ -w "$_rp" ] && printf '0\n' > "$_rp" 2>/dev/null || true
        done
        : > "$state/ready"
        trap - EXIT
        echo "Guest bridge $bridge: $address/24, members $members, uplink $uplink"
        ;;
    status)
        load_state
        brctl show "$bridge"
        ip -4 addr show dev "$bridge"
        iptables -L OPWR_OUT -n -v
        iptables -L OPWR_IN -n -v
        iptables -t nat -L OPWR_REDIRECT -n -v
        cat "$state/dhcp.log"
        ;;
    stop)
        load_state
        cleanup
        [ ! -d "/sys/class/net/$bridge" ] || { echo 'Bridge restoration requires inspection.' >&2; exit 1; }
        for member in $members; do [ -e "/sys/class/net/br0/brif/$member" ] || exit 1; done
        echo 'Guest bridge removed and original membership restored.'
        ;;
    *) echo 'Usage: guest-policy.sh start INTERFACE [INTERFACE ...], status, stop' >&2; exit 2;;
esac
