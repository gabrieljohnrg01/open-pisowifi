#!/bin/sh
# Customer Portal JSON API (/cgi-bin/api?action=...)
# Identifies the calling device strictly by its own ARP/neighbor MAC ($REMOTE_ADDR).
# Actions: status, slot-open, claim, pause, resume, voucher

. "$OPENWIFI_LIB_DIR/store.sh"
. "$OPENWIFI_LIB_DIR/firewall.sh"
. "$OPENWIFI_LIB_DIR/shaping.sh"

store_init

json_reply() {
    _code="${1:-200 OK}"
    _body="$2"
    printf "Status: %s\r\n" "$_code"
    printf "Content-Type: application/json\r\n"
    printf "Cache-Control: no-store\r\n\r\n"
    printf "%s\n" "$_body"
    exit 0
}

qparam() {
    echo "$QUERY_STRING" | tr '&' '\n' | awk -F= -v k="$1" '$1==k {print $2; exit}'
}

CLIENT_IP="${REMOTE_ADDR:-}"
CLIENT_MAC="$(ip_to_mac "$CLIENT_IP")"
[ -n "$CLIENT_MAC" ] || json_reply "400 Bad Request" '{"error":"Unable to resolve client MAC address"}'

ACTION="$(qparam action)"
BODY=""
if [ "$REQUEST_METHOD" = "POST" ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ]; then
    BODY="$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)"
fi

grant_time() {
    _add_min="$1"
    _down="$2"
    _up="$3"
    _data_mb="$4"
    _now="$(now_ts)"
    _add_sec=$((_add_min * 60))
    _add_bytes=$((_data_mb * 1048576))

    _sf="$(session_file "$CLIENT_MAC")"
    _cur_rem=0
    _cur_cap=0
    _cur_used=0
    if [ -f "$_sf" ]; then
        # shellcheck disable=SC1090
        . "$_sf"
        _cur_rem="$(session_remaining)"
        _cur_cap="${DATA_CAP_BYTES:-0}"
        _cur_used="${BYTES_USED:-0}"
    fi

    _new_rem=$((_cur_rem + _add_sec))
    _new_exp=$((_now + _new_rem))
    _new_cap=0
    if [ "$_cur_cap" -gt 0 ] || [ "$_add_bytes" -gt 0 ]; then
        _new_cap=$((_cur_cap + _add_bytes))
    fi

    if [ -n "${IP:-}" ] && [ "$IP" != "$CLIENT_IP" ]; then
        _cur_used=$((_cur_used + $(fw_mac_bytes "$CLIENT_MAC")))
    fi
    fw_allow_mac "$CLIENT_MAC" "$_new_rem" "$CLIENT_IP" || return 1
    if ! session_write "$CLIENT_MAC" "$CLIENT_IP" "active" "$_new_exp" "$_new_rem" "$_down" "$_up" "$_new_cap" "$_cur_used"; then
        fw_block_mac "$CLIENT_MAC" "$CLIENT_IP" || ip link set br-opw down
        return 1
    fi
    shaping_set_client "$CLIENT_IP" "$_down" "$_up" || true
}

case "$ACTION" in
  status|"")
    _sf="$(session_file "$CLIENT_MAC")"
    _state="disconnected"
    _rem=0
    _down=0
    _up=0
    _cap=0
    _used=0
    if [ -f "$_sf" ]; then
        # shellcheck disable=SC1090
        . "$_sf"
        _state="$STATE"
        _rem="$(session_remaining)"
        _down="$DOWN_KBPS"
        _up="$UP_KBPS"
        _cap="${DATA_CAP_BYTES:-0}"
        _used="${BYTES_USED:-0}"
        if [ "$_cap" -gt 0 ]; then
            _live="$(fw_mac_bytes "$CLIENT_MAC")"
            _used=$(( _used + ${_live:-0} ))
        fi
        [ "$_rem" -eq 0 ] && [ "$_state" = "active" ] && _state="disconnected"
    fi

    slot_read
    _slot_owner="none"
    _slot_left=0
    _slot_pesos=0
    if [ -n "$SLOT_MAC" ]; then
        _now="$(now_ts)"
        _slot_left=$((SLOT_EXPIRES - _now))
        [ "$_slot_left" -lt 0 ] && _slot_left=0
        if [ "$SLOT_MAC" = "$CLIENT_MAC" ]; then
            _slot_owner="self"
            _slot_pesos="${SLOT_PESOS:-0}"
        else
            _slot_owner="other"
        fi
    fi

    _wan="true"
    if [ -f "${RUN_DIR}/wan.online" ] && [ "$(cat "${RUN_DIR}/wan.online" 2>/dev/null)" = "0" ]; then
        _wan="false"
    fi
    _cb="true"
    if [ -f "${RUN_DIR}/coinbox.online" ] && [ "$(cat "${RUN_DIR}/coinbox.online" 2>/dev/null)" = "0" ]; then
        _cb="false"
    fi
    [ -s "$META_CACHE" ] || meta_cache_rebuild
    _meta="$(cat "$META_CACHE" 2>/dev/null || echo '"title":"OpenPisoWiFi","rates":[]')"
    _shape=false
    shaping_ready && _shape=true
    json_reply "200 OK" "{${_meta},\"bandwidth_enforced\":${_shape},\"wan_online\":${_wan},\"coinbox_online\":${_cb},\"mac\":\"${CLIENT_MAC}\",\"ip\":\"${CLIENT_IP}\",\"state\":\"${_state}\",\"remaining_sec\":${_rem},\"down_kbps\":${_down},\"up_kbps\":${_up},\"data_cap_bytes\":${_cap},\"bytes_used\":${_used},\"slot\":{\"owner\":\"${_slot_owner}\",\"seconds_left\":${_slot_left},\"pesos\":${_slot_pesos}}}"
    ;;

  slot-open)
    if [ -f "${RUN_DIR}/wan.online" ] && [ "$(cat "${RUN_DIR}/wan.online" 2>/dev/null)" = "0" ]; then
        json_reply "503 Service Unavailable" '{"error":"Internet is currently unavailable. Coin slot is disabled."}'
    fi
    if [ -f "${RUN_DIR}/coinbox.online" ] && [ "$(cat "${RUN_DIR}/coinbox.online" 2>/dev/null)" = "0" ]; then
        json_reply "503 Service Unavailable" '{"error":"Coin slot is currently inactive/offline."}'
    fi
    slot_read
    _now="$(now_ts)"
    _tout="$(cfg_get '@.slot_timeout_sec' 60)"
    if [ -n "$SLOT_MAC" ] && [ "$SLOT_MAC" != "$CLIENT_MAC" ] && [ "${SLOT_EXPIRES:-0}" -gt "$_now" ]; then
        json_reply "409 Conflict" '{"error":"Coin slot is currently in use by another customer"}'
    fi
    _pesos=0
    [ "$SLOT_MAC" = "$CLIENT_MAC" ] && _pesos="${SLOT_PESOS:-0}"
    slot_write "$CLIENT_MAC" "$CLIENT_IP" "$_pesos" $((_now + _tout)) "main"
    json_reply "200 OK" "{\"ok\":true,\"seconds_left\":${_tout},\"pesos\":${_pesos}}"
    ;;

  slot-close)
    slot_read
    if [ "$SLOT_MAC" = "$CLIENT_MAC" ] && [ "${SLOT_PESOS:-0}" -eq 0 ]; then
        slot_clear
    fi
    json_reply "200 OK" '{"ok":true}'
    ;;

  claim)
    slot_read
    if [ "$SLOT_MAC" != "$CLIENT_MAC" ]; then
        json_reply "400 Bad Request" '{"error":"You do not own the active coin slot"}'
    fi
    if [ "${SLOT_PESOS:-0}" -le 0 ]; then
        slot_clear
        json_reply "400 Bad Request" '{"error":"No coins inserted yet"}'
    fi
    _pesos="$SLOT_PESOS"
    set -- $(rate_for_pesos "$_pesos")
    _min="$1"; _down="$2"; _up="$3"; _mb="$4"
    grant_time "$_min" "$_down" "$_up" "$_mb" || json_reply "503 Service Unavailable" '{"error":"Unable to apply network access"}'
    sales_record "$CLIENT_MAC" "coin" "$_pesos" "$_min" "slot"
    slot_clear
    json_reply "200 OK" "{\"ok\":true,\"pesos\":${_pesos},\"minutes_added\":${_min}}"
    ;;

  pause)
    _sf="$(session_file "$CLIENT_MAC")"
    [ -f "$_sf" ] || json_reply "404 Not Found" '{"error":"No active session"}'
    # shellcheck disable=SC1090
    . "$_sf"
    [ "$STATE" = "active" ] || json_reply "400 Bad Request" '{"error":"Session is not active"}'
    _rem="$(session_remaining)"
    [ "$_rem" -gt 0 ] || json_reply "400 Bad Request" '{"error":"Session already expired"}'
    _live="$(fw_mac_bytes "$CLIENT_MAC")"
    _used=$(( ${BYTES_USED:-0} + ${_live:-0} ))
    fw_block_mac "$CLIENT_MAC" "$CLIENT_IP" || { ip link set br-opw down; json_reply "503 Service Unavailable" '{"error":"Unable to block session"}'; }
    session_write "$CLIENT_MAC" "$CLIENT_IP" "paused" 0 "$_rem" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$_used" || json_reply "500 Internal Server Error" '{"error":"Unable to save paused session"}'
    shaping_clear_client "$CLIENT_IP" || true
    json_reply "200 OK" "{\"ok\":true,\"state\":\"paused\",\"remaining_sec\":${_rem}}"
    ;;

  resume)
    _sf="$(session_file "$CLIENT_MAC")"
    [ -f "$_sf" ] || json_reply "404 Not Found" '{"error":"No paused session"}'
    # shellcheck disable=SC1090
    . "$_sf"
    [ "$STATE" = "paused" ] || json_reply "400 Bad Request" '{"error":"Session is not paused"}'
    [ "${REMAINING_SEC:-0}" -gt 0 ] || json_reply "400 Bad Request" '{"error":"No remaining time"}'
    _exp=$(( $(now_ts) + REMAINING_SEC ))
    fw_allow_mac "$CLIENT_MAC" "$REMAINING_SEC" "$CLIENT_IP" || json_reply "503 Service Unavailable" '{"error":"Unable to resume access"}'
    if ! session_write "$CLIENT_MAC" "$CLIENT_IP" "active" "$_exp" "$REMAINING_SEC" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$BYTES_USED"; then
        fw_block_mac "$CLIENT_MAC" "$CLIENT_IP" || ip link set br-opw down
        json_reply "500 Internal Server Error" '{"error":"Unable to save session"}'
    fi
    shaping_set_client "$CLIENT_IP" "$DOWN_KBPS" "$UP_KBPS" || true
    json_reply "200 OK" "{\"ok\":true,\"state\":\"active\",\"remaining_sec\":${REMAINING_SEC}}"
    ;;

  voucher)
    _code="$(echo "$BODY" | jsonfilter -e '@.code' 2>/dev/null | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-')"
    [ -n "$_code" ] || json_reply "400 Bad Request" '{"error":"Voucher code required"}'
    _vf="${VOUCHERS_DIR}/${_code}.vch"
    [ -f "$_vf" ] || json_reply "404 Not Found" '{"error":"Invalid or already used voucher code"}'
    # shellcheck disable=SC1090
    . "$_vf"
    _pending="${_vf}.redeeming"
    [ ! -e "$_pending" ] && mv "$_vf" "$_pending" || json_reply "409 Conflict" '{"error":"Voucher unavailable"}'
    if ! grant_time "$V_MINUTES" "$V_DOWN_KBPS" "$V_UP_KBPS" "$V_DATA_MB"; then
        mv "$_pending" "$_vf"
        json_reply "503 Service Unavailable" '{"error":"Unable to apply network access"}'
    fi
    rm -f "$_pending"
    sales_record "$CLIENT_MAC" "voucher" "${V_PESOS:-0}" "$V_MINUTES" "$_code"
    json_reply "200 OK" "{\"ok\":true,\"code\":\"${_code}\",\"minutes_added\":${V_MINUTES}}"
    ;;

  *)
    json_reply "400 Bad Request" '{"error":"Unknown action"}'
    ;;
esac
