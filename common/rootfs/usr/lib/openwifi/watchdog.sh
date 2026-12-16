#!/bin/sh
# OpenPisoWiFi self-healing watchdogs & optional DNS adult-site shield
# 1. WireGuard stale-handshake recovery (for CGNAT / dynamic WAN IPs)
# 2. Optional adult-site blocklist using StevenBlack's open-source hosts list

SHIELD_CONF="/etc/openwifi/shield-adult.conf"
SHIELD_URL="https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/porn-only/hosts"

watchdog_wg_check() {
    command -v wg >/dev/null 2>&1 || return 0
    ip link show wg0 >/dev/null 2>&1 || return 0

    _now="$(date +%s)"
    _latest="$(wg show wg0 latest-handshakes 2>/dev/null | awk '{print $2}' | sort -nr | head -n1)"
    [ -n "$_latest" ] || return 0

    # If handshake is older than 180s, re-kick wg0 interface
    if [ "$_latest" -gt 0 ] && [ $((_now - _latest)) -gt 180 ]; then
        logger -t openwifi-watchdog "wg0 handshake stale ($((_now - _latest))s) — restarting wg0"
        ifdown wg0 2>/dev/null || true
        sleep 2
        ifup wg0 2>/dev/null || true
    fi
}

shield_apply() {
    _enable="$1"
    if [ "$_enable" = "true" ] || [ "$_enable" = "1" ]; then
        if [ ! -s "$SHIELD_CONF" ]; then
            logger -t openwifi-shield "Downloading open-source StevenBlack porn-only blocklist..."
            curl -fsSL --max-time 30 "$SHIELD_URL" 2>/dev/null \
                | awk '/^0\.0\.0\.0 / && $2 != "0.0.0.0" { print "server=/" $2 "/" }' \
                > "${SHIELD_CONF}.tmp" && mv "${SHIELD_CONF}.tmp" "$SHIELD_CONF"
        fi
        if [ -s "$SHIELD_CONF" ]; then
            uci -q del_list "dhcp.@dnsmasq[0].serversfile=${SHIELD_CONF}" || true
            uci add_list "dhcp.@dnsmasq[0].serversfile=${SHIELD_CONF}"
            uci commit dhcp
            /etc/init.d/dnsmasq reload >/dev/null 2>&1 || true
        fi
    else
        uci -q del_list "dhcp.@dnsmasq[0].serversfile=${SHIELD_CONF}" || true
        uci commit dhcp
        /etc/init.d/dnsmasq reload >/dev/null 2>&1 || true
    fi
}
