# Keep the shared session API consistent with RP2725 policy.
def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Shared CGI changed: {before[:70]}")
    return text.replace(before, after, 1)


def adapt_session_cgi(name, text):
    if name == 'api':
        text = replace_once(text, '''    session_write "$CLIENT_MAC" "$CLIENT_IP" "active" "$_new_exp" "$_new_rem" "$_down" "$_up" "$_new_cap" "$_cur_used"
    fw_allow_mac "$CLIENT_MAC" "$_new_rem"
    shaping_set_client "$CLIENT_IP" "$_down" "$_up"''', '''    if [ -n "${IP:-}" ] && [ "$IP" != "$CLIENT_IP" ]; then
        _cur_used=$((_cur_used + $(fw_mac_bytes "$CLIENT_MAC")))
    fi
    fw_allow_mac "$CLIENT_MAC" "$_new_rem" "$CLIENT_IP" || return 1
    if ! session_write "$CLIENT_MAC" "$CLIENT_IP" "active" "$_new_exp" "$_new_rem" "$_down" "$_up" "$_new_cap" "$_cur_used"; then
        fw_block_mac "$CLIENT_MAC" "$CLIENT_IP" || ip link set br-opw down
        return 1
    fi
    shaping_set_client "$CLIENT_IP" "$_down" "$_up" || true''')
        text = replace_once(text, '''    grant_time "$_min" "$_down" "$_up" "$_mb"
    sales_record''', '''    grant_time "$_min" "$_down" "$_up" "$_mb" || json_reply "503 Service Unavailable" '{"error":"Unable to apply network access"}'
    sales_record''')
        text = replace_once(text, '''    session_write "$CLIENT_MAC" "$CLIENT_IP" "paused" 0 "$_rem" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$_used"
    fw_block_mac "$CLIENT_MAC" "$CLIENT_IP"
    shaping_clear_client "$CLIENT_IP"''', '''    fw_block_mac "$CLIENT_MAC" "$CLIENT_IP" || { ip link set br-opw down; json_reply "503 Service Unavailable" '{"error":"Unable to block session"}'; }
    session_write "$CLIENT_MAC" "$CLIENT_IP" "paused" 0 "$_rem" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$_used" || json_reply "500 Internal Server Error" '{"error":"Unable to save paused session"}'
    shaping_clear_client "$CLIENT_IP" || true''')
        text = replace_once(text, '''    session_write "$CLIENT_MAC" "$CLIENT_IP" "active" "$_exp" "$REMAINING_SEC" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$BYTES_USED"
    fw_allow_mac "$CLIENT_MAC" "$REMAINING_SEC"
    shaping_set_client "$CLIENT_IP" "$DOWN_KBPS" "$UP_KBPS"''', '''    fw_allow_mac "$CLIENT_MAC" "$REMAINING_SEC" "$CLIENT_IP" || json_reply "503 Service Unavailable" '{"error":"Unable to resume access"}'
    if ! session_write "$CLIENT_MAC" "$CLIENT_IP" "active" "$_exp" "$REMAINING_SEC" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$BYTES_USED"; then
        fw_block_mac "$CLIENT_MAC" "$CLIENT_IP" || ip link set br-opw down
        json_reply "500 Internal Server Error" '{"error":"Unable to save session"}'
    fi
    shaping_set_client "$CLIENT_IP" "$DOWN_KBPS" "$UP_KBPS" || true''')
        text = replace_once(text, '''    rm -f "$_vf"
    grant_time "$V_MINUTES" "$V_DOWN_KBPS" "$V_UP_KBPS" "$V_DATA_MB"
    sales_record''', '''    _pending="${_vf}.redeeming"
    [ ! -e "$_pending" ] && mv "$_vf" "$_pending" || json_reply "409 Conflict" '{"error":"Voucher unavailable"}'
    if ! grant_time "$V_MINUTES" "$V_DOWN_KBPS" "$V_UP_KBPS" "$V_DATA_MB"; then
        mv "$_pending" "$_vf"
        json_reply "503 Service Unavailable" '{"error":"Unable to apply network access"}'
    fi
    rm -f "$_pending"
    sales_record''')
    elif name == 'admin':
        text = replace_once(text, '''    session_write "$_mac" "$_ip" "active" "$_exp" "$_sec" "$_down" "$_up" 0 0
    fw_allow_mac "$_mac" "$_sec"
    [ -n "$_ip" ] && shaping_set_client "$_ip" "$_down" "$_up"''', '''    [ -n "$_ip" ] || _ip="$(fw_guest_ip "$_mac")"
    fw_allow_mac "$_mac" "$_sec" "$_ip" || json_reply "503 Service Unavailable" '{"error":"Guest is unavailable or network policy failed"}'
    if ! session_write "$_mac" "$_ip" "active" "$_exp" "$_sec" "$_down" "$_up" 0 0; then
        fw_block_mac "$_mac" "$_ip" || ip link set br-opw down
        json_reply "500 Internal Server Error" '{"error":"Unable to save session"}'
    fi
    shaping_set_client "$_ip" "$_down" "$_up" || true''')
        text = replace_once(text, '''    fw_block_mac "$_mac" "$_ip"
    [ -n "$_ip" ] && shaping_clear_client "$_ip"''', '''    fw_block_mac "$_mac" "$_ip" || { ip link set br-opw down; json_reply "503 Service Unavailable" '{"error":"Unable to block session"}'; }
    [ -z "$_ip" ] || shaping_clear_client "$_ip" || true''')
    if name == 'api':
        marker = '    json_reply "200 OK" "{${_meta},'
        text = replace_once(text, marker, r'''    _shape=false
    shaping_ready && _shape=true
    json_reply "200 OK" "{${_meta},\"bandwidth_enforced\":${_shape},''')
    if name == 'admin':
        marker = '    json_reply "200 OK" "{\\"platform\\":'
        text = replace_once(text, marker, r'''    _shape=false
    shaping_ready && _shape=true
    json_reply "200 OK" "{\"bandwidth_enforced\":${_shape},\"platform\":''')
    return text
