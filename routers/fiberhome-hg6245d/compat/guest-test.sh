#!/bin/sh
# Controlled guest network test. Only the selected guest interface is moved.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
state=/var/run/openwifi-guest-test
bridge=br-opw
subnet=10.0.0.0/24
address=10.0.0.1
portal_port=8790
umask 077

load_state() {
    [ -r "$state/member" ] && [ -r "$state/uplink" ] || { echo 'Guest test not configured.' >&2; exit 1; }
    IFS= read -r member < "$state/member"
    IFS= read -r uplink < "$state/uplink"
    case "$member" in wl0|wl0.1|wl1|wl1.1|eth2.0|eth3.0) ;; *) exit 1;; esac
    case "$uplink" in eth0.0|eth1.0) ;; *) exit 1;; esac
}

revoke() {
    [ -r "$state/client" ] || return 0
    read -r client mac < "$state/client"
    iptables -D OPWT_OUT -o "$uplink" -s "$client" -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true
    iptables -D OPWT_IN -i "$uplink" -d "$client" -m state --state ESTABLISHED,RELATED -j RETURN 2>/dev/null || true
    iptables -t nat -D OPWT_REDIRECT -s "$client" -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true
    rm -f "$state/client"
}

cleanup() {
    set +e
    revoke
    if [ -r "$state/dhcp.pid" ]; then
        read -r pid < "$state/dhcp.pid"
        case "$pid" in ''|*[!0-9]*|0|1) ;; *)
            if [ "$(readlink "/proc/$pid/exe" 2>/dev/null)" = "$here/busybox-armel" ]; then kill "$pid"; fi;; esac
    fi
    if [ -r "$state/forwarding" ]; then cat "$state/forwarding" > /proc/sys/net/ipv4/ip_forward; fi
    iptables -D INPUT -i "$bridge" -j OPWT_LOCAL 2>/dev/null
    iptables -D FORWARD -i "$bridge" -j OPWT_OUT 2>/dev/null
    iptables -D FORWARD -o "$bridge" -j OPWT_IN 2>/dev/null
    iptables -t nat -D PREROUTING -i "$bridge" -p tcp --dport 80 -j OPWT_REDIRECT 2>/dev/null
    iptables -t nat -D POSTROUTING -s "$subnet" -o "$uplink" -j OPWT_POST 2>/dev/null
    ip6tables -D INPUT -i "$bridge" -j OPWT6_DROP 2>/dev/null
    ip6tables -D FORWARD -i "$bridge" -j OPWT6_DROP 2>/dev/null
    ip6tables -D FORWARD -o "$bridge" -j OPWT6_DROP 2>/dev/null
    for chain in OPWT_LOCAL OPWT_OUT OPWT_IN; do iptables -F "$chain" 2>/dev/null; iptables -X "$chain" 2>/dev/null; done
    for chain in OPWT_REDIRECT OPWT_POST; do iptables -t nat -F "$chain" 2>/dev/null; iptables -t nat -X "$chain" 2>/dev/null; done
    ip6tables -F OPWT6_DROP 2>/dev/null; ip6tables -X OPWT6_DROP 2>/dev/null
    if [ -e "/sys/class/net/$bridge/brif/$member" ]; then brctl delif "$bridge" "$member"; fi
    if [ ! -e "/sys/class/net/br0/brif/$member" ]; then brctl addif br0 "$member"; fi
    if [ -d "/sys/class/net/$bridge" ]; then ip link set "$bridge" down; brctl delbr "$bridge"; fi
    rm -f "$state/dhcp.pid" "$state/leases" "$state/udhcpd.conf" "$state/dhcp.log" "$state/forwarding" "$state/member" "$state/uplink" "$state/dns" "$state/client"
    rmdir "$state" 2>/dev/null
    set -e
}

case "${1:-status}" in
    start)
        member=${2:-}
        case "$member" in wl0|wl0.1|wl1|wl1.1|eth2.0|eth3.0) ;; *) echo 'Provide a guest interface such as wl0 or eth2.0.' >&2; exit 2;; esac
        [ -e "/sys/class/net/br0/brif/$member" ] || { echo 'Guest interface is not a member of br0.' >&2; exit 1; }
        [ ! -d "$state" ] && [ ! -d "/sys/class/net/$bridge" ] || { echo 'Guest test already exists; stop it first.' >&2; exit 1; }
        uplink=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}')
        dns=$(ip -4 route show default | awk 'NR==1 {for(i=1;i<NF;i++) if($i=="via") print $(i+1)}')
        case "$uplink" in eth0.0|eth1.0) ;; *) echo 'An Ethernet default route is required.' >&2; exit 1;; esac
        case "$dns" in ''|*[!0-9.]*) echo 'Upstream gateway unavailable.' >&2; exit 1;; esac
        if ip -4 route show | grep -q '^10\.0\.0\.'; then echo 'Guest network already routed.' >&2; exit 1; fi
        for chain in OPWT_LOCAL OPWT_OUT OPWT_IN; do if iptables -S "$chain" >/dev/null 2>&1; then exit 1; fi; done
        for chain in OPWT_REDIRECT OPWT_POST; do if iptables -t nat -S "$chain" >/dev/null 2>&1; then exit 1; fi; done
        if ip6tables -S OPWT6_DROP >/dev/null 2>&1; then exit 1; fi
        mkdir "$state"
        printf '%s\n' "$member" > "$state/member"
        printf '%s\n' "$uplink" > "$state/uplink"
        printf '%s\n' "$dns" > "$state/dns"
        cat /proc/sys/net/ipv4/ip_forward > "$state/forwarding"
        trap cleanup EXIT
        # Guest forwarding is denied by default, except DNS to the upstream resolver.
        iptables -N OPWT_OUT
        iptables -A OPWT_OUT -o "$uplink" -d "$dns" -p udp --dport 53 -j RETURN
        iptables -A OPWT_OUT -o "$uplink" -d "$dns" -p tcp --dport 53 -j RETURN
        iptables -A OPWT_OUT -j DROP
        iptables -N OPWT_IN
        iptables -A OPWT_IN -i "$uplink" -s "$dns" -p udp --sport 53 -m state --state ESTABLISHED -j RETURN
        iptables -A OPWT_IN -i "$uplink" -s "$dns" -p tcp --sport 53 -m state --state ESTABLISHED -j RETURN
        iptables -A OPWT_IN -j DROP
        iptables -N OPWT_LOCAL
        iptables -A OPWT_LOCAL -p udp --dport 67 -j ACCEPT
        iptables -A OPWT_LOCAL -d "$address" -p tcp --dport "$portal_port" -j ACCEPT
        iptables -A OPWT_LOCAL -d "$address" -p icmp --icmp-type echo-request -j ACCEPT
        iptables -A OPWT_LOCAL -j DROP
        iptables -I FORWARD 1 -i "$bridge" -j OPWT_OUT
        iptables -I FORWARD 1 -o "$bridge" -j OPWT_IN
        iptables -I INPUT 1 -i "$bridge" -j OPWT_LOCAL
        ip6tables -N OPWT6_DROP
        ip6tables -A OPWT6_DROP -j DROP
        ip6tables -I FORWARD 1 -i "$bridge" -j OPWT6_DROP
        ip6tables -I FORWARD 1 -o "$bridge" -j OPWT6_DROP
        ip6tables -I INPUT 1 -i "$bridge" -j OPWT6_DROP
        iptables -t nat -N OPWT_POST
        iptables -t nat -A OPWT_POST -j MASQUERADE
        iptables -t nat -I POSTROUTING 1 -s "$subnet" -o "$uplink" -j OPWT_POST
        iptables -t nat -N OPWT_REDIRECT
        iptables -t nat -A OPWT_REDIRECT -p tcp -j REDIRECT --to-ports "$portal_port"
        iptables -t nat -I PREROUTING 1 -i "$bridge" -p tcp --dport 80 -j OPWT_REDIRECT
        brctl addbr "$bridge"
        ip addr add "$address/24" dev "$bridge"
        ip link set "$bridge" up
        brctl delif br0 "$member"
        brctl addif "$bridge" "$member"
        : > "$state/leases"
        cat > "$state/udhcpd.conf" <<EOF
start 10.0.0.10
end 10.0.0.240
interface $bridge
option subnet 255.255.255.0
option router $address
option dns $dns
option lease 600
lease_file $state/leases
pidfile $state/dhcp.pid
EOF
        "$here/busybox-armel" udhcpd -f "$state/udhcpd.conf" </dev/null > "$state/dhcp.log" 2>&1 &
        pid=$!
        printf '%s\n' "$pid" > "$state/dhcp.pid"
        sleep 1
        kill -0 "$pid"
        printf '1\n' > /proc/sys/net/ipv4/ip_forward
        trap - EXIT
        echo "Guest bridge $bridge: $address/24, member $member, uplink $uplink"
        ;;
    status)
        load_state
        brctl show "$bridge"
        ip -4 addr show dev "$bridge"
        iptables -L OPWT_OUT -n -v
        iptables -L OPWT_IN -n -v
        iptables -t nat -L OPWT_REDIRECT -n -v
        cat "$state/dhcp.log"
        ;;
    authorize)
        load_state
        client=${2:-}
        case "$client" in 10.0.0.*) ;; *) exit 2;; esac
        last=${client##*.}; case "$last" in ''|*[!0-9]*) exit 2;; esac
        [ "$last" -ge 10 ] && [ "$last" -le 240 ] || exit 2
        mac=$(awk -v ip="$client" '$1==ip && $6=="br-opw" && $4!="00:00:00:00:00:00" {print $4; exit}' /proc/net/arp)
        printf '%s\n' "$mac" | grep -qiE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$' || { echo 'Guest address has not been resolved.' >&2; exit 1; }
        revoke
        printf '%s %s\n' "$client" "$mac" > "$state/client"
        trap revoke EXIT
        iptables -I OPWT_OUT 1 -o "$uplink" -s "$client" -m mac --mac-source "$mac" -j RETURN
        iptables -I OPWT_IN 1 -i "$uplink" -d "$client" -m state --state ESTABLISHED,RELATED -j RETURN
        iptables -t nat -I OPWT_REDIRECT 1 -s "$client" -m mac --mac-source "$mac" -j RETURN
        trap - EXIT
        echo "Temporary guest test access granted to $client"
        ;;
    revoke) load_state; revoke;;
    stop) load_state; cleanup; [ ! -d "/sys/class/net/$bridge" ] && [ -e "/sys/class/net/br0/brif/$member" ] || { echo 'Bridge restoration requires inspection.' >&2; exit 1; }; echo 'Guest bridge removed and original membership restored.';;
    *) echo 'Usage: guest-test.sh start {wl0|wl0.1|wl1|wl1.1|eth2.0|eth3.0}, status, authorize IP, revoke, stop' >&2; exit 2;;
esac
