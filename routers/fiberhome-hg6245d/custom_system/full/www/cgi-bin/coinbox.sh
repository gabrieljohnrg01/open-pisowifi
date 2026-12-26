#!/bin/sh
# Dedicated ESP8266/NodeMCU Coinbox Listener (bound to 10.0.0.1:9000 only)
# Routes (via uhttpd error_page -> /cgi-bin/coinbox):
#   GET  /api/coin-slot/state?deviceId=...  -> {"open":true|false,"seconds_left":N,"ota_id":"...","pulse_pin":14,"relay_pin":12,"relay_active_high":true}
#   POST /api/coin-payment                  -> {"deviceId":"...","pesos":5}
#   POST /api/heartbeat                     -> {"deviceId":"...","fw":"1.2.0","rssi":-55,"pulse_pin":14,"relay_pin":12,"pulses":0}
#   GET  /api/ota?key=...                   -> serves ${OPENWIFI_DIR}/coinbox.bin if staged

. "$OPENWIFI_LIB_DIR/store.sh"
store_init

json_reply() {
    printf "Status: %s\r\n" "${1:-200 OK}"
    printf "Content-Type: application/json\r\n"
    printf "Connection: close\r\n\r\n"
    printf "%s\n" "$2"
    exit 0
}

qparam() {
    printf '%s' "${QUERY_STRING:-}" | tr '&' '\n' | awk -F= -v k="$1" '$1==k {print $2; exit}'
}

REQ_PATH="${REQUEST_URI%%\?*}"

# Verify shared secret header (or ?key=... for ESP8266httpUpdate on /api/ota)
SECRET="$(cfg_get '@.coinbox_secret' '')"
if [ -n "$SECRET" ]; then
    _key="${HTTP_X_COINBOX_KEY:-}"
    [ -n "$_key" ] || _key="$(qparam key)"
    if [ "$_key" != "$SECRET" ]; then
        json_reply "403 Forbidden" '{"error":"Invalid coinbox key"}'
    fi
fi

BODY=""
if [ "$REQUEST_METHOD" = "POST" ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ]; then
    BODY="$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)"
fi

OTA_BIN="${OPENWIFI_DIR}/coinbox.bin"
OTA_ID=""
if [ -f "$OTA_BIN" ] && [ -r "${OPENWIFI_DIR}/coinbox.ota_id" ]; then
    OTA_ID="$(tr -cd 'A-Za-z0-9_-' < "${OPENWIFI_DIR}/coinbox.ota_id" 2>/dev/null)"
fi

CB_PULSE_PIN=14
CB_RELAY_PIN=12
CB_RELAY_ACTIVE_HIGH=true
[ -r "${OPENWIFI_DIR}/coinbox-pins.conf" ] && . "${OPENWIFI_DIR}/coinbox-pins.conf" 2>/dev/null || true
PIN_JSON="\"pulse_pin\":${CB_PULSE_PIN:-14},\"relay_pin\":${CB_RELAY_PIN:-12},\"relay_active_high\":${CB_RELAY_ACTIVE_HIGH:-true}"

case "$REQ_PATH" in
  /api/coin-slot/state)
    slot_read
    _now="$(now_ts)"
    if [ -n "$SLOT_MAC" ] && [ "${SLOT_EXPIRES:-0}" -gt "$_now" ]; then
        _left=$((SLOT_EXPIRES - _now))
        json_reply "200 OK" "{\"open\":true,\"seconds_left\":${_left},\"pesos\":${SLOT_PESOS:-0},\"ota_id\":\"${OTA_ID}\",${PIN_JSON}}"
    else
        json_reply "200 OK" "{\"open\":false,\"seconds_left\":0,\"pesos\":0,\"ota_id\":\"${OTA_ID}\",${PIN_JSON}}"
    fi
    ;;

  /api/coin-payment)
    _pesos="$(echo "$BODY" | jsonfilter -e '@.pesos' 2>/dev/null | tr -cd '0-9')"
    [ "${_pesos:-0}" -gt 0 ] || json_reply "400 Bad Request" '{"error":"Invalid pesos value"}'
    slot_read
    _now="$(now_ts)"
    if [ -z "$SLOT_MAC" ]; then
        logger -t openwifi-coinbox "Coin (${_pesos} PHP) dropped with no active slot owner"
        json_reply "409 Conflict" '{"error":"No active slot session"}'
    fi
    _tout="$(cfg_get '@.slot_timeout_sec' 60)"
    _new_pesos=$(( ${SLOT_PESOS:-0} + _pesos ))
    slot_write "$SLOT_MAC" "$SLOT_IP" "$_new_pesos" $((_now + _tout)) "$SLOT_DEVICE"
    logger -t openwifi-coinbox "Accepted ${_pesos} PHP (total ${_new_pesos} PHP) for ${SLOT_MAC}"
    json_reply "200 OK" "{\"ok\":true,\"total_pesos\":${_new_pesos}}"
    ;;

  /api/heartbeat)
    _dev="$(echo "$BODY" | jsonfilter -e '@.deviceId' 2>/dev/null | tr -cd 'A-Za-z0-9_-')"
    _fw="$(echo "$BODY" | jsonfilter -e '@.fw' 2>/dev/null | tr -cd '0-9.')"
    _rssi="$(echo "$BODY" | jsonfilter -e '@.rssi' 2>/dev/null | tr -cd '0-9-')"
    _pp="$(echo "$BODY" | jsonfilter -e '@.pulse_pin' 2>/dev/null | tr -cd '0-9')"
    _rp="$(echo "$BODY" | jsonfilter -e '@.relay_pin' 2>/dev/null | tr -cd '0-9')"
    _ah="$(echo "$BODY" | jsonfilter -e '@.relay_active_high' 2>/dev/null | tr -cd 'a-z')"
    _pulses="$(echo "$BODY" | jsonfilter -e '@.pulses' 2>/dev/null | tr -cd '0-9')"
    [ -n "$_dev" ] || _dev="unknown"
    [ -n "$_pp" ] || _pp="${CB_PULSE_PIN:-14}"
    [ -n "$_rp" ] || _rp="${CB_RELAY_PIN:-12}"
    [ "$_ah" = "false" ] || _ah="true"
    printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$_dev" "${REMOTE_ADDR:-}" "$_fw" "$_rssi" "$(now_ts)" "$_pp" "$_rp" "$_ah" "${_pulses:-0}" > "${RUN_DIR}/coinbox_${_dev}.hb"
    json_reply "200 OK" "{\"ok\":true,\"ota_id\":\"${OTA_ID}\",${PIN_JSON}}"
    ;;

  /api/ota)
    [ -f "$OTA_BIN" ] || json_reply "404 Not Found" '{"error":"No OTA firmware staged"}'
    _sz="$(wc -c < "$OTA_BIN" | tr -d ' ')"
    printf "Status: 200 OK\r\n"
    printf "Content-Type: application/octet-stream\r\n"
    printf "Content-Length: %s\r\n" "$_sz"
    printf "Connection: close\r\n\r\n"
    cat "$OTA_BIN"
    exit 0
    ;;

  *)
    json_reply "404 Not Found" '{"error":"Unknown coinbox endpoint"}'
    ;;
esac
