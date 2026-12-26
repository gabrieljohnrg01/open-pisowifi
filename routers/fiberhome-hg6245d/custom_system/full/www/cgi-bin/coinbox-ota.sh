#!/bin/sh
# ESP8266 Coinbox Wi-Fi OTA Firmware Staging CGI (/cgi-bin/coinbox-ota)
# Protected by Admin Bearer token (admin_user:admin_pass).
#   POST /cgi-bin/coinbox-ota               -> validates 0xE9 ESP8266 .bin & stages OTA
#   POST /cgi-bin/coinbox-ota?action=clear  -> clears staged OTA firmware

. "$OPENWIFI_LIB_DIR/store.sh"
. "$OPENWIFI_LIB_DIR/license.sh"
store_init

json_reply() {
    printf "Status: %s\r\n" "${1:-200 OK}"
    printf "Content-Type: application/json\r\n"
    printf "Cache-Control: no-store\r\n\r\n"
    printf "%s\n" "$2"
    exit 0
}

ADMIN_USER="$(cfg_get '@.admin_username' 'admin')"
ADMIN_PASS="$(cfg_get '@.admin_password' '')"
AUTH_HDR="${HTTP_AUTHORIZATION:-}"
PROVIDED="${AUTH_HDR#Bearer }"
LOGIN_USER="${PROVIDED%%:*}"
LOGIN_PASS="${PROVIDED#*:}"
AUTH_OK=0
if [ -n "$ADMIN_PASS" ] && [ "$PROVIDED" = "${ADMIN_USER}:${ADMIN_PASS}" ]; then
    AUTH_OK=1
elif [ -n "$LOGIN_USER" ] && [ "$LOGIN_USER" != "$PROVIDED" ] && cloud_verify_login "$LOGIN_USER" "$LOGIN_PASS"; then
    AUTH_OK=1
fi
[ "$AUTH_OK" -eq 1 ] || json_reply "401 Unauthorized" '{"error":"Admin authentication required"}'
[ "$REQUEST_METHOD" = "POST" ] || json_reply "405 Method Not Allowed" '{"error":"POST required"}'

ACTION="$(printf '%s' "${QUERY_STRING:-}" | tr '&' '\n' | awk -F= '$1=="action" {print $2; exit}')"
OTA_BIN="${OPENWIFI_DIR}/coinbox.bin"
OTA_ID_FILE="${OPENWIFI_DIR}/coinbox.ota_id"

if [ "$ACTION" = "clear" ]; then
    rm -f "$OTA_BIN" "$OTA_ID_FILE"
    json_reply "200 OK" '{"ok":true,"ota_staged":false}'
fi

[ "${CONTENT_LENGTH:-0}" -ge 32768 ] || json_reply "400 Bad Request" '{"error":"Firmware file too small (min 32 KB)"}'
[ "${CONTENT_LENGTH:-0}" -le 524288 ] || json_reply "413 Payload Too Large" '{"error":"Firmware file too large (max 512 KB)"}'

TMP_BIN="${OPENWIFI_DIR}/coinbox.bin.tmp.$$"
rm -f "$TMP_BIN"
dd bs=4096 count=$(( (CONTENT_LENGTH + 4095) / 4096 )) 2>/dev/null | head -c "$CONTENT_LENGTH" > "$TMP_BIN"

ACTUAL_SZ="$(wc -c < "$TMP_BIN" 2>/dev/null | tr -d ' ')"
if [ "${ACTUAL_SZ:-0}" -ne "$CONTENT_LENGTH" ]; then
    rm -f "$TMP_BIN"
    json_reply "400 Bad Request" '{"error":"Incomplete firmware upload"}'
fi

# Verify ESP8266 ROM image magic byte (0xE9 = octal 351)
MAGIC="$(dd if="$TMP_BIN" bs=1 count=1 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \r\n' | tr 'A-F' 'a-f')"
if [ "$MAGIC" != "e9" ]; then
    rm -f "$TMP_BIN"
    json_reply "400 Bad Request" '{"error":"Invalid ESP8266 firmware (.bin must start with 0xE9 magic byte)"}'
fi

OTA_ID="$(sha256sum "$TMP_BIN" 2>/dev/null | awk '{print substr($1,1,12)}')"
[ -n "$OTA_ID" ] || OTA_ID="$(date +%s)"

mv "$TMP_BIN" "$OTA_BIN"
chmod 644 "$OTA_BIN"
printf '%s\n' "$OTA_ID" > "${OTA_ID_FILE}.tmp.$$"
mv "${OTA_ID_FILE}.tmp.$$" "$OTA_ID_FILE"

json_reply "200 OK" "{\"ok\":true,\"ota_staged\":true,\"ota_id\":\"${OTA_ID}\",\"size\":${ACTUAL_SZ}}"
