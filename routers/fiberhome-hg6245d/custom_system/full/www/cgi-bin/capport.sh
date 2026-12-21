#!/bin/sh
# RFC 8910 Captive Portal API (/cgi-bin/capport)
# Advertised via DHCP Option 114 so Android 11+ and iOS 14+ trigger the native
# "Sign in to Wi-Fi network" popup immediately (even before DNS/WAN probes).

. "$OPENWIFI_LIB_DIR/store.sh"
. "$OPENWIFI_LIB_DIR/firewall.sh"
store_init

printf "Status: 200 OK\r\n"
printf "Content-Type: application/captive+json\r\n"
printf "Cache-Control: private, no-store\r\n\r\n"

CLIENT_MAC="$(ip_to_mac "${REMOTE_ADDR:-}")"
if [ -n "$CLIENT_MAC" ]; then
    _sf="$(session_file "$CLIENT_MAC")"
    if [ -f "$_sf" ]; then
        # shellcheck disable=SC1090
        . "$_sf"
        if [ "$STATE" = "active" ]; then
            _rem="$(session_remaining)"
            if [ "$_rem" -gt 0 ] && fw_ready && [ -r "$(fw_auth_file "$CLIENT_MAC")" ] && grep -qxF "$REMOTE_ADDR" "$(fw_auth_file "$CLIENT_MAC")"; then
                printf '{"captive":false,"seconds-remaining":%s,"venue-info-url":"http://10.0.0.1:8790/"}\n' "$_rem"
                exit 0
            fi
        fi
    fi
fi

printf '{"captive":true,"user-portal-url":"http://10.0.0.1:8790/"}\n'
