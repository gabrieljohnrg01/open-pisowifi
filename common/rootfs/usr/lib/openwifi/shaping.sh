#!/bin/sh
# OpenPisoWiFi per-client bandwidth shaping using tc (HTB + IFB)
# Download is shaped on br-lan egress; upload is mirrored to ifb0 and shaped there.

LAN_DEV="br-lan"
IFB_DEV="ifb0"
MAX_RATE="1000mbit"

shaping_init() {
    command -v tc >/dev/null 2>&1 || return 0

    # Setup IFB for upload shaping
    if ! ip link show "$IFB_DEV" >/dev/null 2>&1; then
        ip link add "$IFB_DEV" type ifb 2>/dev/null || return 0
    fi
    ip link set "$IFB_DEV" up 2>/dev/null || true

    # Download root qdisc on br-lan
    if ! tc qdisc show dev "$LAN_DEV" | grep -q "htb 1:"; then
        tc qdisc del dev "$LAN_DEV" root 2>/dev/null || true
        tc qdisc add dev "$LAN_DEV" root handle 1: htb default 9999
        tc class add dev "$LAN_DEV" parent 1: classid 1:1 htb rate "$MAX_RATE"
        tc class add dev "$LAN_DEV" parent 1:1 classid 1:9999 htb rate "$MAX_RATE"
    fi

    # Redirect br-lan ingress -> ifb0 for upload shaping
    if ! tc qdisc show dev "$LAN_DEV" | grep -q "ingress"; then
        tc qdisc add dev "$LAN_DEV" handle ffff: ingress 2>/dev/null || true
        tc filter add dev "$LAN_DEV" parent ffff: protocol ip u32 match u32 0 0 \
            action mirred egress redirect dev "$IFB_DEV" 2>/dev/null || true
    fi

    if ! tc qdisc show dev "$IFB_DEV" | grep -q "htb 2:"; then
        tc qdisc del dev "$IFB_DEV" root 2>/dev/null || true
        tc qdisc add dev "$IFB_DEV" root handle 2: htb default 9999
        tc class add dev "$IFB_DEV" parent 2: classid 2:1 htb rate "$MAX_RATE"
        tc class add dev "$IFB_DEV" parent 2:1 classid 2:9999 htb rate "$MAX_RATE"
    fi
}

# Derive a deterministic class minor ID (10..4090) from IPv4 last two octets
ip_class_id() {
    _o3="$(echo "$1" | cut -d. -f3)"
    _o4="$(echo "$1" | cut -d. -f4)"
    echo $(( ((_o3 % 15) * 256) + _o4 + 10 ))
}

shaping_set_client() {
    _ip="$1"
    _down_kbps="${2:-10240}"
    _up_kbps="${3:-5120}"
    [ -n "$_ip" ] || return 0
    command -v tc >/dev/null 2>&1 || return 0

    shaping_init
    _cid="$(ip_class_id "$_ip")"

    # Download limit (dst IP on br-lan)
    tc class replace dev "$LAN_DEV" parent 1:1 classid "1:${_cid}" \
        htb rate "${_down_kbps}kbit" ceil "${_down_kbps}kbit" 2>/dev/null || true
    tc filter replace dev "$LAN_DEV" protocol ip parent 1: prio "$_cid" \
        u32 match ip dst "${_ip}/32" flowid "1:${_cid}" 2>/dev/null || true

    # Upload limit (src IP on ifb0)
    tc class replace dev "$IFB_DEV" parent 2:1 classid "2:${_cid}" \
        htb rate "${_up_kbps}kbit" ceil "${_up_kbps}kbit" 2>/dev/null || true
    tc filter replace dev "$IFB_DEV" protocol ip parent 2: prio "$_cid" \
        u32 match ip src "${_ip}/32" flowid "2:${_cid}" 2>/dev/null || true
}

shaping_clear_client() {
    _ip="$1"
    [ -n "$_ip" ] || return 0
    command -v tc >/dev/null 2>&1 || return 0
    _cid="$(ip_class_id "$_ip")"

    tc filter del dev "$LAN_DEV" parent 1: prio "$_cid" 2>/dev/null || true
    tc class del dev "$LAN_DEV" classid "1:${_cid}" 2>/dev/null || true
    tc filter del dev "$IFB_DEV" parent 2: prio "$_cid" 2>/dev/null || true
    tc class del dev "$IFB_DEV" classid "2:${_cid}" 2>/dev/null || true
}
