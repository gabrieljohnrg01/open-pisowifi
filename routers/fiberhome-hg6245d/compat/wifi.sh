#!/bin/sh
# Auto-configure open Piso WiFi SSIDs on HG6245D (wl0 = 2.4G, wl1 = 5G)
# Matches OpenWrt/Ruijie default naming: OpenPisoWiFi-XXXX and OpenPisoWiFi-XXXX 5G
set -u

OPENWIFI_DIR=${OPENWIFI_DIR:-/fhconf/openpisowifi}
ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
JSONFILTER="$ROOT/usr/lib/openwifi/bin/jsonfilter"

get_base_ssid() {
    custom=""
    if [ -r "$OPENWIFI_DIR/config.json" ] && [ -r "$JSONFILTER" ]; then
        custom=$(/bin/sh "$JSONFILTER" -i "$OPENWIFI_DIR/config.json" -e '@.wifi_ssid' 2>/dev/null || true)
    fi
    if [ -n "$custom" ]; then
        printf '%s\n' "$custom"
        return 0
    fi
    mac_hex=$(cat /sys/class/net/br0/address /sys/class/net/wl0/address 2>/dev/null | head -n 1 | tr -d ':' | tr 'a-f' 'A-F' | tail -c 5)
    [ -n "$mac_hex" ] || mac_hex="0001"
    printf 'OpenPisoWiFi-%s\n' "$mac_hex"
}

apply_iface() {
    iface=$1
    ssid=$2
    [ -d "/sys/class/net/$iface" ] || return 0

    if command -v wl >/dev/null 2>&1; then
        # Stop vendor WPA daemons so they do not reject open clients or re-enable WPA
        killall nas wscd eapd 2>/dev/null || true
        # Broadcom wl requires clearing wsec/eap restrictions and setting ssid while UP
        wl -i "$iface" bss down >/dev/null 2>&1 || true
        wl -i "$iface" wsec 0 >/dev/null 2>&1 || true
        wl -i "$iface" wpa_auth 0 >/dev/null 2>&1 || true
        wl -i "$iface" auth 0 >/dev/null 2>&1 || true
        wl -i "$iface" eap_restrict 0 >/dev/null 2>&1 || true
        wl -i "$iface" wsec_restrict 0 >/dev/null 2>&1 || true
        wl -i "$iface" wpa_cap 0 >/dev/null 2>&1 || true
        wl -i "$iface" closed 0 >/dev/null 2>&1 || true
        wl -i "$iface" up >/dev/null 2>&1 || true
        wl -i "$iface" bss up >/dev/null 2>&1 || true
        wl -i "$iface" ssid "$ssid" >/dev/null 2>&1 || true
        actual=$(wl -i "$iface" ssid 2>/dev/null | tr '\n' ' ')
        echo "Wi-Fi [$iface] set via wl -> $ssid (OPEN) | actual: $actual"
        return 0
    fi

    if command -v iwpriv >/dev/null 2>&1; then
        iwpriv "$iface" set AuthMode=OPEN >/dev/null 2>&1 || true
        iwpriv "$iface" set EncrypType=NONE >/dev/null 2>&1 || true
        iwpriv "$iface" set SSID="$ssid" >/dev/null 2>&1 || true
        echo "Wi-Fi [$iface] set via iwpriv -> $ssid (OPEN)"
        return 0
    fi

    if command -v iwconfig >/dev/null 2>&1; then
        iwconfig "$iface" key off >/dev/null 2>&1 || true
        iwconfig "$iface" essid "$ssid" >/dev/null 2>&1 || true
        echo "Wi-Fi [$iface] set via iwconfig -> $ssid (OPEN)"
        return 0
    fi

    echo "Wi-Fi [$iface] skipped: no wl/iwpriv/iwconfig CLI found"
    return 0
}

BASE=$(get_base_ssid)
apply_iface wl0 "$BASE"
apply_iface wl1 "${BASE} 5G"

# Re-apply once after 15s in case vendor startup daemon overwrites SSID late in boot
if [ "${1:-}" != "--once" ]; then
    (sleep 15; /bin/sh "$0" --once >> /var/custom_boot.log 2>&1) </dev/null >/dev/null 2>&1 &
fi
