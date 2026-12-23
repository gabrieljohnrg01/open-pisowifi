#!/bin/sh
# RP2725 session policy. Guest chains are created by guest-policy.sh.
RP_GUEST_STATE=/var/run/openwifi-guest

fw_ready() {
    [ -f "$RP_GUEST_STATE/ready" ] && [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] &&
        iptables -C FORWARD -i br-opw -j OPWR_OUT >/dev/null 2>&1 &&
        iptables -C FORWARD -o br-opw -j OPWR_IN >/dev/null 2>&1 &&
        iptables -C INPUT -i br-opw -j OPWR_LOCAL >/dev/null 2>&1 &&
        iptables -C OPWR_OUT -j DROP >/dev/null 2>&1 &&
        iptables -C OPWR_IN -j DROP >/dev/null 2>&1 &&
        iptables -t nat -C OPWR_REDIRECT -p tcp -j REDIRECT --to-ports 8790 >/dev/null 2>&1 &&
        iptables -t nat -C PREROUTING -i br-opw -p tcp --dport 80 -j OPWR_REDIRECT >/dev/null 2>&1 &&
        ip6tables -C FORWARD -i br-opw -j OPWR6_DROP >/dev/null 2>&1 &&
        ip6tables -C FORWARD -o br-opw -j OPWR6_DROP >/dev/null 2>&1
}

fw_valid_mac() { printf '%s\n' "$1" | grep -qiE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'; }
fw_valid_ip() {
    case "$1" in 10.0.0.*) ;; *) return 1;; esac
    local host=${1##*.}
    case "$host" in ''|*[!0-9]*) return 1;; esac
    [ "$host" -ge 10 ] && [ "$host" -le 240 ]
}
fw_auth_file() { printf '%s/auth/%s\n' "$RP_GUEST_STATE" "$(printf '%s' "$1" | tr 'A-F:' 'a-f_')"; }
fw_guest_ip() {
    awk -v mac="$1" '$6=="br-opw" && tolower($4)==tolower(mac) && $3=="0x2" {print $1; exit}' /proc/net/arp
}

fw_remove_rules() {
    local mac=$1 ip=$2 uplink=$3
    iptables -D OPWR_OUT -o "$uplink" -s "$ip" -m mac --mac-source "$mac" -j ACCEPT 2>/dev/null || true
    iptables -D OPWR_IN -i "$uplink" -d "$ip" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
    iptables -t nat -D OPWR_REDIRECT -s "$ip" -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true
    iptables -t nat -D OPWR_DNS -s "$ip" -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true
}

fw_block_mac() {
    local mac=$1 ip=${2:-} file uplink
    fw_valid_mac "$mac" || return 1
    file=$(fw_auth_file "$mac")
    [ ! -r "$file" ] || IFS= read -r ip < "$file"
    [ -n "$ip" ] || return 0
    fw_valid_ip "$ip" || return 1
    [ -r "$RP_GUEST_STATE/uplink" ] || return 1
    IFS= read -r uplink < "$RP_GUEST_STATE/uplink"
    fw_remove_rules "$mac" "$ip" "$uplink"
    if iptables -C OPWR_OUT -o "$uplink" -s "$ip" -m mac --mac-source "$mac" -j ACCEPT 2>/dev/null ||
        iptables -C OPWR_IN -i "$uplink" -d "$ip" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null ||
        iptables -t nat -C OPWR_REDIRECT -s "$ip" -m mac --mac-source "$mac" -j RETURN 2>/dev/null; then return 1; fi
    rm -f "$file"
}

fw_allow_mac() {
    local mac=$1 duration=$2 ip=${3:-} file uplink old current
    fw_ready && fw_valid_mac "$mac" || return 1
    case "$duration" in ''|*[!0-9]*) return 1;; esac
    [ "$duration" -gt 0 ] || return 1
    current=$(fw_guest_ip "$mac")
    [ -n "$ip" ] || ip=$current
    fw_valid_ip "$ip" && [ "$current" = "$ip" ] || return 1
    IFS= read -r uplink < "$RP_GUEST_STATE/uplink"
    file=$(fw_auth_file "$mac")
    if [ -r "$file" ]; then
        IFS= read -r old < "$file"
        if [ "$old" = "$ip" ] && iptables -C OPWR_OUT -o "$uplink" -s "$ip" -m mac --mac-source "$mac" -j ACCEPT >/dev/null 2>&1 &&
            iptables -C OPWR_IN -i "$uplink" -d "$ip" -m state --state ESTABLISHED,RELATED -j ACCEPT >/dev/null 2>&1 &&
            iptables -t nat -C OPWR_REDIRECT -s "$ip" -m mac --mac-source "$mac" -j RETURN >/dev/null 2>&1; then return 0; fi
        fw_block_mac "$mac" "$old" || return 1
    fi
    # A DHCP address can have only one active authorization.
    for old in "$RP_GUEST_STATE/auth/"*; do
        [ -f "$old" ] || continue
        if grep -qxF "$ip" "$old"; then return 1; fi
    done
    if iptables -I OPWR_OUT 1 -o "$uplink" -s "$ip" -m mac --mac-source "$mac" -j ACCEPT &&
        iptables -I OPWR_IN 1 -i "$uplink" -d "$ip" -m state --state ESTABLISHED,RELATED -j ACCEPT &&
        iptables -t nat -I OPWR_REDIRECT 1 -s "$ip" -m mac --mac-source "$mac" -j RETURN &&
        (iptables -t nat -I OPWR_DNS 1 -s "$ip" -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true) &&
        printf '%s\n' "$ip" > "$file"; then return 0; fi
    fw_remove_rules "$mac" "$ip" "$uplink"
    rm -f "$file"
    return 1
}

fw_mac_bytes() {
    local mac=$1 file ip
    fw_valid_mac "$mac" || { echo 0; return; }
    file=$(fw_auth_file "$mac")
    [ -r "$file" ] || { echo 0; return; }
    IFS= read -r ip < "$file"
    { iptables -L OPWR_OUT -n -v -x 2>/dev/null; iptables -L OPWR_IN -n -v -x 2>/dev/null; } |
        awk -v mac="$mac" -v ip="$ip" '$3=="ACCEPT" && (($8==ip || $8==ip "/32") && index(tolower($0),tolower(mac)) || $9==ip || $9==ip "/32") {total+=$2} END {printf "%.0f\n",total}'
}
fw_set_antitether() {
    local en=$1
    iptables -D OPWR_OUT -m ttl --ttl-eq 62 -j DROP 2>/dev/null || true
    iptables -D OPWR_OUT -m ttl --ttl-eq 126 -j DROP 2>/dev/null || true
    if [ "$en" = "true" ]; then
        iptables -I OPWR_OUT 1 -m ttl --ttl-eq 62 -j DROP 2>/dev/null || return 1
        iptables -I OPWR_OUT 1 -m ttl --ttl-eq 126 -j DROP 2>/dev/null || return 1
    fi
    return 0
}

fw_set_antivpn() {
    local en=$1 p
    for p in 1194 51820 500 4500 1701; do
        iptables -D OPWR_OUT -p udp --dport "$p" -j DROP 2>/dev/null || true
    done
    for p in 1194 1723 1080 3128 8388 853; do
        iptables -D OPWR_OUT -p tcp --dport "$p" -j DROP 2>/dev/null || true
    done
    if [ "$en" = "true" ]; then
        for p in 1194 51820 500 4500 1701; do
            iptables -I OPWR_OUT 1 -p udp --dport "$p" -j DROP 2>/dev/null || return 1
        done
        for p in 1194 1723 1080 3128 8388 853; do
            iptables -I OPWR_OUT 1 -p tcp --dport "$p" -j DROP 2>/dev/null || return 1
        done
    fi
    return 0
}
