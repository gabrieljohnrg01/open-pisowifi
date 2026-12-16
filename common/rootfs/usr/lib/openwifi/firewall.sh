#!/bin/sh
# OpenPisoWiFi nftables firewall helper
# Manages MAC authorization, byte-counter reading (for data caps),
# walled-garden DNS resolution, and anti-tethering toggle.

FW_TABLE="inet openwifi"
FW_NFT_FILE="/etc/openwifi/portal.nft"
ANTITETHER_FILE="/etc/nftables.d/30-openwifi-antitether.nft"

fw_ensure_table() {
    if ! nft list table $FW_TABLE >/dev/null 2>&1; then
        [ -f "$FW_NFT_FILE" ] && nft -f "$FW_NFT_FILE"
    fi
}

fw_allow_mac() {
    _mac="$(echo "$1" | tr 'A-F' 'a-f')"
    _timeout="$2" # seconds (optional)
    fw_ensure_table
    # Remove first to reset timeout cleanly
    nft delete element $FW_TABLE authorized_macs "{ $_mac }" 2>/dev/null || true
    if [ -n "$_timeout" ] && [ "$_timeout" -gt 0 ]; then
        nft add element $FW_TABLE authorized_macs "{ $_mac timeout ${_timeout}s }" 2>/dev/null
    else
        nft add element $FW_TABLE authorized_macs "{ $_mac }" 2>/dev/null
    fi
}

fw_block_mac() {
    _mac="$(echo "$1" | tr 'A-F' 'a-f')"
    nft delete element $FW_TABLE authorized_macs "{ $_mac }" 2>/dev/null || true
    # Flush existing conntrack entries for this client's IP if known
    _ip="$2"
    if [ -n "$_ip" ] && command -v conntrack >/dev/null 2>&1; then
        conntrack -D -s "$_ip" >/dev/null 2>&1 || true
        conntrack -D -d "$_ip" >/dev/null 2>&1 || true
    fi
}

# Read total bytes accounted by nftables for a MAC (approximate upload+download counter)
fw_mac_bytes() {
    _mac="$(echo "$1" | tr 'A-F' 'a-f')"
    nft list set $FW_TABLE authorized_macs 2>/dev/null \
        | grep -i "$_mac" \
        | sed -n 's/.*bytes \([0-9]*\).*/\1/p' \
        | head -n1
}

# Refresh walled_garden IPv4 set from config.json walled_garden_hosts
fw_refresh_walled_garden() {
    _cfg="/etc/openwifi/config.json"
    [ -f "$_cfg" ] || return 0
    fw_ensure_table

    _ips=""
    _i=0
    while true; do
        _host="$(jsonfilter -i "$_cfg" -e "@.walled_garden_hosts[$_i]" 2>/dev/null)"
        [ -n "$_host" ] || break
        for _ip in $(nslookup "$_host" 2>/dev/null | awk '/^Address [0-9]+: / {print $3}' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'); do
            _ips="${_ips} ${_ip}"
        done
        _i=$((_i + 1))
    done

    nft flush set $FW_TABLE walled_garden 2>/dev/null || true
    for _ip in $_ips; do
        nft add element $FW_TABLE walled_garden "{ $_ip }" 2>/dev/null || true
    done
}

# Toggle anti-tethering chain dynamically
fw_set_antitether() {
    _enable="$1"
    if [ "$_enable" = "true" ] || [ "$_enable" = "1" ]; then
        if ! nft list chain inet fw4 openwifi_anti_tether >/dev/null 2>&1; then
            /etc/init.d/firewall reload >/dev/null 2>&1 || true
        fi
    else
        nft flush chain inet fw4 openwifi_anti_tether 2>/dev/null || true
    fi
}

# Toggle anti-VPN chain dynamically
fw_set_antivpn() {
    _enable="$1"
    if [ "$_enable" = "true" ] || [ "$_enable" = "1" ]; then
        if ! nft list chain inet fw4 openwifi_anti_vpn >/dev/null 2>&1; then
            /etc/init.d/firewall reload >/dev/null 2>&1 || true
        fi
    else
        nft flush chain inet fw4 openwifi_anti_vpn 2>/dev/null || true
    fi
}
