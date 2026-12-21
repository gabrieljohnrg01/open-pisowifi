#!/bin/sh
# Dedicated guest bridge: download HTB and upload ingress policing.
SHAPE_BRIDGE=br-opw
SHAPE_STATE=/var/run/openwifi-guest

shaping_ready() { [ -f "$SHAPE_STATE/shaping.ready" ]; }
shaping_init() {
    shaping_ready && return 0
    [ -d /sys/class/net/br-opw ] || return 1
    if ! tc qdisc add dev "$SHAPE_BRIDGE" root handle 1: htb default 4094; then return 1; fi
    if tc class add dev "$SHAPE_BRIDGE" parent 1: classid 1:1 htb rate 1000mbit &&
        tc class add dev "$SHAPE_BRIDGE" parent 1:1 classid 1:4094 htb rate 1000mbit &&
        tc qdisc add dev "$SHAPE_BRIDGE" handle ffff: ingress; then
        : > "$SHAPE_STATE/shaping.ready"
        return 0
    fi
    tc qdisc del dev "$SHAPE_BRIDGE" root handle 1: 2>/dev/null || true
    return 1
}
shaping_set_client() {
    local ip=$1 down=${2:-10240} up=${3:-5120} classid
    shaping_ready || return 1
    fw_valid_ip "$ip" || return 1
    case "$down:$up" in *[!0-9:]*) return 1;; esac
    [ "$down" -ge 1 ] && [ "$down" -le 1000000 ] && [ "$up" -ge 1 ] && [ "$up" -le 1000000 ] || return 1
    classid=$((${ip##*.}+10))
    tc class replace dev "$SHAPE_BRIDGE" parent 1:1 classid "1:$classid" htb rate "${down}kbit" ceil "${down}kbit" || return 1
    tc filter del dev "$SHAPE_BRIDGE" parent 1: protocol ip prio "$classid" 2>/dev/null || true
    tc filter del dev "$SHAPE_BRIDGE" parent ffff: protocol ip prio "$classid" 2>/dev/null || true
    if tc filter add dev "$SHAPE_BRIDGE" parent 1: protocol ip prio "$classid" u32 match ip dst "$ip/32" flowid "1:$classid" &&
        tc filter add dev "$SHAPE_BRIDGE" parent ffff: protocol ip prio "$classid" u32 match ip src "$ip/32" police rate "${up}kbit" burst 64k drop flowid :1; then return 0; fi
    shaping_clear_client "$ip"
    rm -f "$SHAPE_STATE/shaping.ready"
    return 1
}
shaping_clear_client() {
    local ip=${1:-} classid
    fw_valid_ip "$ip" || return 0
    [ -d /sys/class/net/br-opw ] || return 0
    classid=$((${ip##*.}+10))
    tc filter del dev "$SHAPE_BRIDGE" parent 1: protocol ip prio "$classid" 2>/dev/null || true
    tc filter del dev "$SHAPE_BRIDGE" parent ffff: protocol ip prio "$classid" 2>/dev/null || true
    tc class del dev "$SHAPE_BRIDGE" classid "1:$classid" 2>/dev/null || true
}
