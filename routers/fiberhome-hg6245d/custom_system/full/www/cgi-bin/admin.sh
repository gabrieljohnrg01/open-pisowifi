#!/bin/sh
# Operator Admin JSON API (/cgi-bin/admin?action=...)
# Protected by Bearer token (admin_password from ${OPENWIFI_DIR}/config.json).
# Actions: overview, grant, kick, voucher-create, voucher-delete, settings, vlan-add, vlan-remove

. "$OPENWIFI_LIB_DIR/store.sh"
. "$OPENWIFI_LIB_DIR/firewall.sh"
. "$OPENWIFI_LIB_DIR/shaping.sh"
. "$OPENWIFI_LIB_DIR/watchdog.sh"
. "$OPENWIFI_LIB_DIR/vlan.sh"
. "$OPENWIFI_LIB_DIR/license.sh"

store_init

json_reply() {
    printf "Status: %s\r\n" "${1:-200 OK}"
    printf "Content-Type: application/json\r\n"
    printf "Cache-Control: no-store\r\n\r\n"
    printf "%s\n" "$2"
    exit 0
}

qparam() {
    echo "$QUERY_STRING" | tr '&' '\n' | awk -F= -v k="$1" '$1==k {print $2; exit}'
}

# Verify Bearer <username-or-cloud-email>:<password> -> determine role (admin or operator)
ADMIN_USER="$(cfg_get '@.admin_username' 'admin')"
ADMIN_PASS="$(cfg_get '@.admin_password' '')"
OP_USER="$(cfg_get '@.operator_username' 'operator')"
OP_PASS="$(cfg_get '@.operator_password' '')"
AUTH_HDR="${HTTP_AUTHORIZATION:-}"
PROVIDED="${AUTH_HDR#Bearer }"
LOGIN_USER="${PROVIDED%%:*}"
LOGIN_PASS="${PROVIDED#*:}"
ROLE=""
CUR_USER=""
if [ -n "$ADMIN_PASS" ] && [ "$PROVIDED" = "${ADMIN_USER}:${ADMIN_PASS}" ]; then
    ROLE="admin"
    CUR_USER="$ADMIN_USER"
elif [ -n "$LOGIN_USER" ] && [ "$LOGIN_USER" != "$PROVIDED" ] && cloud_verify_login "$LOGIN_USER" "$LOGIN_PASS"; then
    ROLE="admin"
    CUR_USER="$CLOUD_EMAIL"
elif [ -n "$OP_PASS" ] && [ "$PROVIDED" = "${OP_USER}:${OP_PASS}" ]; then
    ROLE="operator"
    CUR_USER="$OP_USER"
else
    json_reply "401 Unauthorized" '{"error":"Invalid username/email or password"}'
fi

require_admin() {
    [ "$ROLE" = "admin" ] || json_reply "403 Forbidden" '{"error":"Admin access required"}'
}

require_license() {
    license_is_valid || json_reply "402 Payment Required" '{"error":"License required — activate this device in License Settings (1 credit / year) to make changes"}'
}

ACTION="$(qparam action)"
BODY=""
if [ "$REQUEST_METHOD" = "POST" ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ]; then
    BODY="$(dd bs=1 count="$CONTENT_LENGTH" 2>/dev/null)"
fi

case "$ACTION" in
  local-upgrade-open)
    require_admin
    [ "$REQUEST_METHOD" = POST ] || json_reply "405 Method Not Allowed" '{"error":"POST required"}'
    . "$OPENWIFI_LIB_DIR/local-upgrade.sh"
    _management="$(upgrade_open "${REMOTE_ADDR:-}")" || json_reply "503 Service Unavailable" '{"error":"Stock management access is unavailable"}'
    _temporary=false
    fw_valid_ip "${REMOTE_ADDR:-}" && _temporary=true
    json_reply "200 OK" "{\"url\":\"http://${_management}/management/update.asp\",\"home\":\"http://${_management}/\",\"seconds\":${UPGRADE_WINDOW_SECONDS},\"temporary\":${_temporary}}"
    ;;
  local-upgrade-close)
    require_admin
    [ "$REQUEST_METHOD" = POST ] || json_reply "405 Method Not Allowed" '{"error":"POST required"}'
    . "$OPENWIFI_LIB_DIR/local-upgrade.sh"
    upgrade_close || json_reply "503 Service Unavailable" '{"error":"Unable to close the maintenance window"}'
    json_reply "200 OK" '{"ok":true}'
    ;;
  overview|"")
    # Build sessions JSON array
    _sess_json="["
    _first=1
    for _sf in "${SESSIONS_DIR}"/*.sess; do
        [ -f "$_sf" ] || continue
        # shellcheck disable=SC1090
        . "$_sf"
        _rem="$(session_remaining)"
        _live="$(fw_mac_bytes "$MAC")"
        _used=$(( ${BYTES_USED:-0} + ${_live:-0} ))
        [ "$_first" -eq 0 ] && _sess_json="${_sess_json},"
        _first=0
        _sess_json="${_sess_json}{\"mac\":\"${MAC}\",\"ip\":\"${IP}\",\"state\":\"${STATE}\",\"remaining_sec\":${_rem},\"down_kbps\":${DOWN_KBPS},\"up_kbps\":${UP_KBPS},\"bytes_used\":${_used}}"
    done
    _sess_json="${_sess_json}]"

    # Build vouchers JSON array
    _vch_json="["
    _first=1
    for _vf in "${VOUCHERS_DIR}"/*.vch; do
        [ -f "$_vf" ] || continue
        # shellcheck disable=SC1090
        . "$_vf"
        [ "$_first" -eq 0 ] && _vch_json="${_vch_json},"
        _first=0
        _vch_json="${_vch_json}{\"code\":\"${V_CODE}\",\"minutes\":${V_MINUTES},\"pesos\":${V_PESOS},\"down_kbps\":${V_DOWN_KBPS},\"up_kbps\":${V_UP_KBPS}}"
    done
    _vch_json="${_vch_json}]"

    # Earnings totals (all-time, current calendar month, and last 24h)
    _now="$(now_ts)"
    _day_ago=$((_now - 86400))
    _month_start="$(date -d "$(date +%Y-%m-01) 00:00:00" +%s 2>/dev/null || echo $((_now - 2592000)))"
    _earn_total="$(awk -F, 'NR>1 {s+=$4} END {print s+0}' "$SALES_LOG" 2>/dev/null)"
    _earn_month="$(awk -F, -v t="$_month_start" 'NR>1 && $1>=t {s+=$4} END {print s+0}' "$SALES_LOG" 2>/dev/null)"
    _earn_24h="$(awk -F, -v t="$_day_ago" 'NR>1 && $1>=t {s+=$4} END {print s+0}' "$SALES_LOG" 2>/dev/null)"
    _tx_count="$(awk 'END {print (NR>1?NR-1:0)}' "$SALES_LOG" 2>/dev/null)"

    _at="$(cfg_get '@.anti_tether' 'true')"
    _av="$(cfg_get '@.anti_vpn' 'true')"
    _sh="$(cfg_get '@.adult_shield' 'false')"
    _title="$(cfg_get '@.portal_title' 'OpenPisoWiFi')"
    _rates="$(jsonfilter -i "$CONFIG_FILE" -e '@.rates' 2>/dev/null || echo '[]')"

    _plat="orangepi"
    [ -f ${OPENWIFI_DIR}/platform ] && _plat="$(tr -cd 'a-z0-9-' < ${OPENWIFI_DIR}/platform)"
    _ver="dev"
    [ -f ${OPENWIFI_DIR}/version ] && _ver="$(tr -cd 'A-Za-z0-9._-' < ${OPENWIFI_DIR}/version)"
    GPIO_CHIP="gpiochip0"
    COIN_PULSE_PIN=12
    COIN_RELAY_PIN=11
    COIN_RELAY_ACTIVE_HIGH=1
    COIN_POWERCUT=1
    [ -f ${OPENWIFI_DIR}/gpio.conf ] && . ${OPENWIFI_DIR}/gpio.conf
    _pc_bool="true"; [ "$COIN_POWERCUT" = "0" ] && _pc_bool="false"
    _ah_bool="true"; [ "$COIN_RELAY_ACTIVE_HIGH" = "0" ] && _ah_bool="false"

    _lic_json="$(license_status_json)"
    _cloud_json="$(cloud_status_json)"

    # Coinbox telemetry & staged Wi-Fi OTA metadata
    _cb_devs="["
    _cb_first=1
    _cb_any=false
    for _hb in "${RUN_DIR}"/coinbox_*.hb; do
        [ -f "$_hb" ] || continue
        IFS="$(printf '\t')" read -r _cd _cip _cfw _crssi _cts _cpp _crp _cah _cpulses < "$_hb" 2>/dev/null || continue
        _cage=$((_now - ${_cts:-0}))
        _con=false
        if [ "$_cage" -le 45 ]; then
            _con=true
            _cb_any=true
        fi
        [ -n "$_cpp" ] || _cpp=14
        [ -n "$_crp" ] || _crp=12
        [ "$_cah" = "false" ] || _cah="true"
        [ "$_cb_first" -eq 0 ] && _cb_devs="${_cb_devs},"
        _cb_first=0
        _cb_devs="${_cb_devs}{\"id\":\"${_cd}\",\"ip\":\"${_cip}\",\"fw\":\"${_cfw}\",\"rssi\":${_crssi:-0},\"online\":${_con},\"age_sec\":${_cage},\"pulse_pin\":${_cpp},\"relay_pin\":${_crp},\"relay_active_high\":${_cah},\"pulses\":${_cpulses:-0}}"
    done
    _cb_devs="${_cb_devs}]"
    CB_PULSE_PIN=14
    CB_RELAY_PIN=12
    CB_RELAY_ACTIVE_HIGH=true
    [ -r ${OPENWIFI_DIR}/coinbox-pins.conf ] && . ${OPENWIFI_DIR}/coinbox-pins.conf 2>/dev/null || true
    _ota_staged=false
    _ota_id=""
    _ota_size=0
    if [ -f ${OPENWIFI_DIR}/coinbox.bin ]; then
        _ota_staged=true
        _ota_size="$(wc -c < ${OPENWIFI_DIR}/coinbox.bin 2>/dev/null | tr -d ' ')"
        [ -r ${OPENWIFI_DIR}/coinbox.ota_id ] && _ota_id="$(tr -cd 'A-Za-z0-9_-' < ${OPENWIFI_DIR}/coinbox.ota_id 2>/dev/null)"
    fi
    _cb_secret=""
    [ "$ROLE" = "admin" ] && _cb_secret="$(cfg_get '@.coinbox_secret' 'openwifi-local-key')"
    _cb_ssid=""
    if command -v uci >/dev/null 2>&1; then
        _cb_ssid="$(uci -q get wireless.@wifi-iface[0].ssid 2>/dev/null | tr -cd 'A-Za-z0-9 _-')"
    elif command -v wl >/dev/null 2>&1; then
        _cb_ssid="$(wl -i wl0 ssid 2>/dev/null | sed -n 's/^Current SSID: "\(.*\)"/\1/p' | tr -cd 'A-Za-z0-9 _-')"
    fi
    _cb_json="{\"online\":${_cb_any},\"devices\":${_cb_devs},\"pins\":{\"pulse_pin\":${CB_PULSE_PIN:-14},\"relay_pin\":${CB_RELAY_PIN:-12},\"relay_active_high\":${CB_RELAY_ACTIVE_HIGH:-true}},\"ota_staged\":${_ota_staged},\"ota_id\":\"${_ota_id}\",\"ota_size\":${_ota_size:-0},\"secret\":\"${_cb_secret}\",\"ssid\":\"${_cb_ssid}\"}"

    _shape=false
    shaping_ready && _shape=true
    json_reply "200 OK" "{\"bandwidth_enforced\":${_shape},\"platform\":\"${_plat}\",\"version\":\"${_ver}\",\"license\":${_lic_json},\"cloud\":${_cloud_json},\"coinbox\":${_cb_json},\"role\":\"${ROLE}\",\"username\":\"${CUR_USER}\",\"accounts\":{\"admin_username\":\"${ADMIN_USER}\",\"operator_username\":\"${OP_USER}\"},\"gpio\":{\"chip\":\"${GPIO_CHIP}\",\"pulse_pin\":${COIN_PULSE_PIN},\"relay_pin\":${COIN_RELAY_PIN},\"relay_active_high\":${_ah_bool},\"powercut\":${_pc_bool}},\"title\":\"${_title}\",\"anti_tether\":${_at},\"anti_vpn\":${_av},\"adult_shield\":${_sh},\"earnings\":{\"total_pesos\":${_earn_total},\"monthly_pesos\":${_earn_month},\"last_24h_pesos\":${_earn_24h},\"transactions\":${_tx_count}},\"sessions\":${_sess_json},\"vouchers\":${_vch_json},\"rates\":${_rates}}"
    ;;

  grant)
    require_admin
    require_license
    _mac="$(echo "$BODY" | jsonfilter -e '@.mac' 2>/dev/null | tr 'A-F' 'a-f' | tr -cd '0-9a-f:')"
    _ip="$(echo "$BODY" | jsonfilter -e '@.ip' 2>/dev/null | tr -cd '0-9.')"
    _min="$(echo "$BODY" | jsonfilter -e '@.minutes' 2>/dev/null | tr -cd '0-9')"
    _down="$(echo "$BODY" | jsonfilter -e '@.down_kbps' 2>/dev/null | tr -cd '0-9')"
    _up="$(echo "$BODY" | jsonfilter -e '@.up_kbps' 2>/dev/null | tr -cd '0-9')"
    [ ${#_mac} -eq 17 ] && [ "${_min:-0}" -gt 0 ] || json_reply "400 Bad Request" '{"error":"Valid mac and minutes required"}'
    _down="${_down:-$(cfg_get '@.default_down_kbps' 10240)}"
    _up="${_up:-$(cfg_get '@.default_up_kbps' 5120)}"
    _sec=$((_min * 60))
    _exp=$(( $(now_ts) + _sec ))
    [ -n "$_ip" ] || _ip="$(fw_guest_ip "$_mac")"
    fw_allow_mac "$_mac" "$_sec" "$_ip" || json_reply "503 Service Unavailable" '{"error":"Guest is unavailable or network policy failed"}'
    if ! session_write "$_mac" "$_ip" "active" "$_exp" "$_sec" "$_down" "$_up" 0 0; then
        fw_block_mac "$_mac" "$_ip" || ip link set br-opw down
        json_reply "500 Internal Server Error" '{"error":"Unable to save session"}'
    fi
    shaping_set_client "$_ip" "$_down" "$_up" || true
    sales_record "$_mac" "admin" 0 "$_min" "manual-grant"
    json_reply "200 OK" '{"ok":true}'
    ;;

  kick)
    require_admin
    require_license
    _mac="$(echo "$BODY" | jsonfilter -e '@.mac' 2>/dev/null | tr 'A-F' 'a-f' | tr -cd '0-9a-f:')"
    [ ${#_mac} -eq 17 ] || json_reply "400 Bad Request" '{"error":"Valid mac required"}'
    _sf="$(session_file "$_mac")"
    _ip=""
    if [ -f "$_sf" ]; then
        # shellcheck disable=SC1090
        . "$_sf"
        _ip="$IP"
    fi
    fw_block_mac "$_mac" "$_ip" || { ip link set br-opw down; json_reply "503 Service Unavailable" '{"error":"Unable to block session"}'; }
    [ -z "$_ip" ] || shaping_clear_client "$_ip" || true
    session_delete "$_mac"
    json_reply "200 OK" '{"ok":true}'
    ;;

  voucher-create)
    require_license
    _min="$(echo "$BODY" | jsonfilter -e '@.minutes' 2>/dev/null | tr -cd '0-9')"
    _pesos="$(echo "$BODY" | jsonfilter -e '@.pesos' 2>/dev/null | tr -cd '0-9')"
    _down="$(echo "$BODY" | jsonfilter -e '@.down_kbps' 2>/dev/null | tr -cd '0-9')"
    _up="$(echo "$BODY" | jsonfilter -e '@.up_kbps' 2>/dev/null | tr -cd '0-9')"
    _mb="$(echo "$BODY" | jsonfilter -e '@.data_mb' 2>/dev/null | tr -cd '0-9')"
    [ "${_min:-0}" -gt 0 ] || json_reply "400 Bad Request" '{"error":"minutes required"}'
    _code="WIFI-$(head -c 3 /dev/urandom | hexdump -ve '1/1 "%02X"')"
    voucher_create "$_code" "$_min" "${_down:-10240}" "${_up:-5120}" "${_mb:-0}" "${_pesos:-0}"
    json_reply "200 OK" "{\"ok\":true,\"code\":\"${_code}\"}"
    ;;

  voucher-delete)
    require_license
    _code="$(echo "$BODY" | jsonfilter -e '@.code' 2>/dev/null | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-')"
    rm -f "${VOUCHERS_DIR}/${_code}.vch"
    json_reply "200 OK" '{"ok":true}'
    ;;

  rates-save)
    require_license
    # Validate rates array via jsonfilter and rebuild config.json atomically
    _rates_json="$(echo "$BODY" | jsonfilter -e '@.rates' 2>/dev/null)"
    [ -n "$_rates_json" ] || json_reply "400 Bad Request" '{"error":"Valid rates array required"}'
    _tmp="${CONFIG_FILE}.tmp.$$"
    awk -v new_rates="$_rates_json" '
      BEGIN { in_rates = 0 }
      /"rates"[ \t]*:/ {
        print "  \"rates\": " new_rates
        in_rates = 1
        if ($0 ~ /\]/) in_rates = 0
        next
      }
      in_rates {
        if ($0 ~ /\]/) in_rates = 0
        next
      }
      { print }
    ' "$CONFIG_FILE" > "$_tmp" && mv "$_tmp" "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE"
    meta_cache_rebuild
    json_reply "200 OK" '{"ok":true}'
    ;;

  toggle-antitether)
    require_admin
    require_license
    _en="$(echo "$BODY" | jsonfilter -e '@.enabled' 2>/dev/null)"
    [ "$_en" = "true" ] || _en="false"
    sed -i "s/\"anti_tether\": *[a-z]*/\"anti_tether\": ${_en}/" "$CONFIG_FILE"
    fw_set_antitether "$_en"
    json_reply "200 OK" "{\"ok\":true,\"anti_tether\":${_en}}"
    ;;

  toggle-antivpn)
    require_admin
    require_license
    _en="$(echo "$BODY" | jsonfilter -e '@.enabled' 2>/dev/null)"
    [ "$_en" = "true" ] || _en="false"
    if grep -q '"anti_vpn"' "$CONFIG_FILE"; then
        sed -i "s/\"anti_vpn\": *[a-z]*/\"anti_vpn\": ${_en}/" "$CONFIG_FILE"
    else
        sed -i "s/\"anti_tether\": *[a-z]*/&,\n  \"anti_vpn\": ${_en}/" "$CONFIG_FILE"
    fi
    fw_set_antivpn "$_en"
    json_reply "200 OK" "{\"ok\":true,\"anti_vpn\":${_en}}"
    ;;

  toggle-shield)
    require_admin
    require_license
    _en="$(echo "$BODY" | jsonfilter -e '@.enabled' 2>/dev/null)"
    [ "$_en" = "true" ] || _en="false"
    sed -i "s/\"adult_shield\": *[a-z]*/\"adult_shield\": ${_en}/" "$CONFIG_FILE"
    shield_apply "$_en"
    json_reply "200 OK" "{\"ok\":true,\"adult_shield\":${_en}}"
    ;;

  account-save|password-save)
    require_admin
    require_license
    _target="$(echo "$BODY" | jsonfilter -e '@.target' 2>/dev/null)"
    _newuser="$(echo "$BODY" | jsonfilter -e '@.username' 2>/dev/null | tr -cd 'A-Za-z0-9_.-')"
    _newpw="$(echo "$BODY" | jsonfilter -e '@.new_password' 2>/dev/null | tr -cd 'A-Za-z0-9_@.!#$%^&*-')"
    case "$_target" in
      admin) _ukey="admin_username"; _pkey="admin_password" ;;
      operator) _ukey="operator_username"; _pkey="operator_password" ;;
      *) json_reply "400 Bad Request" '{"error":"Invalid account target"}' ;;
    esac
    if [ -n "$_newuser" ]; then
        [ ${#_newuser} -ge 3 ] || json_reply "400 Bad Request" '{"error":"Username must be at least 3 characters"}'
        if grep -q "\"${_ukey}\"" "$CONFIG_FILE"; then
            sed -i "s/\"${_ukey}\": *\"[^\"]*\"/\"${_ukey}\": \"${_newuser}\"/" "$CONFIG_FILE"
        else
            sed -i "s/\"portal_title\": *\"[^\"]*\"/&,\n  \"${_ukey}\": \"${_newuser}\"/" "$CONFIG_FILE"
        fi
    fi
    if [ -n "$_newpw" ]; then
        [ ${#_newpw} -ge 4 ] || json_reply "400 Bad Request" '{"error":"Password must be at least 4 characters"}'
        if grep -q "\"${_pkey}\"" "$CONFIG_FILE"; then
            sed -i "s/\"${_pkey}\": *\"[^\"]*\"/\"${_pkey}\": \"${_newpw}\"/" "$CONFIG_FILE"
        else
            sed -i "s/\"admin_password\": *\"[^\"]*\"/&,\n  \"${_pkey}\": \"${_newpw}\"/" "$CONFIG_FILE"
        fi
    fi
    chmod 600 "$CONFIG_FILE"
    json_reply "200 OK" "{\"ok\":true,\"target\":\"${_target}\"}"
    ;;

  coinbox-pins)
    require_admin
    _pp="$(echo "$BODY" | jsonfilter -e '@.pulse_pin' 2>/dev/null | tr -cd '0-9')"
    _rp="$(echo "$BODY" | jsonfilter -e '@.relay_pin' 2>/dev/null | tr -cd '0-9')"
    _ah="$(echo "$BODY" | jsonfilter -e '@.relay_active_high' 2>/dev/null | tr -cd 'a-z')"
    case "$_pp" in 4|5|12|13|14) ;; *) json_reply "400 Bad Request" '{"error":"Invalid Coin Pulse pin (choose D1, D2, D5, D6, or D7)"}' ;; esac
    case "$_rp" in 4|5|12|13|14|255) ;; *) json_reply "400 Bad Request" '{"error":"Invalid Relay pin (choose D1, D2, D5, D6, D7, or Disabled)"}' ;; esac
    [ "$_pp" != "$_rp" ] || json_reply "400 Bad Request" '{"error":"Coin Pulse pin and Relay pin must be different"}'
    [ "$_ah" = "false" ] || _ah="true"
    cat > ${OPENWIFI_DIR}/coinbox-pins.conf <<EOF
CB_PULSE_PIN=${_pp}
CB_RELAY_PIN=${_rp}
CB_RELAY_ACTIVE_HIGH=${_ah}
EOF
    json_reply "200 OK" "{\"ok\":true,\"pulse_pin\":${_pp},\"relay_pin\":${_rp},\"relay_active_high\":${_ah}}"
    ;;

  gpio-save)
    require_admin
    require_license
    _chip="$(echo "$BODY" | jsonfilter -e '@.chip' 2>/dev/null | tr -cd 'A-Za-z0-9_-')"
    _pulse="$(echo "$BODY" | jsonfilter -e '@.pulse_pin' 2>/dev/null | tr -cd '0-9')"
    _relay="$(echo "$BODY" | jsonfilter -e '@.relay_pin' 2>/dev/null | tr -cd '0-9')"
    _ah="$(echo "$BODY" | jsonfilter -e '@.relay_active_high' 2>/dev/null)"
    _pc="$(echo "$BODY" | jsonfilter -e '@.powercut' 2>/dev/null)"
    [ -n "$_chip" ] || _chip="gpiochip0"
    [ -n "$_pulse" ] && [ -n "$_relay" ] || json_reply "400 Bad Request" '{"error":"Valid pulse_pin and relay_pin required"}'
    [ "$_pulse" != "$_relay" ] || json_reply "400 Bad Request" '{"error":"Pulse pin and Relay pin must be different"}'
    _ah_i=1; [ "$_ah" = "false" ] && _ah_i=0
    _pc_i=1; [ "$_pc" = "false" ] && _pc_i=0
    cat > ${OPENWIFI_DIR}/gpio.conf <<EOF
GPIO_CHIP='${_chip}'
COIN_PULSE_PIN=${_pulse}
COIN_RELAY_PIN=${_relay}
COIN_RELAY_ACTIVE_HIGH=${_ah_i}
COIN_POWERCUT=${_pc_i}
EOF
    [ -x /etc/init.d/openwifi-coingpio ] && /etc/init.d/openwifi-coingpio restart >/dev/null 2>&1 || true
    json_reply "200 OK" '{"ok":true}'
    ;;

  vlan-add)
    require_admin
    require_license
    _vid="$(echo "$BODY" | jsonfilter -e '@.vlan_id' 2>/dev/null | tr -cd '0-9')"
    vlan_add "$_vid" >/dev/null 2>&1 || json_reply "400 Bad Request" '{"error":"Failed to add VLAN"}'
    json_reply "200 OK" "{\"ok\":true,\"vlan_id\":${_vid}}"
    ;;

  vlan-remove)
    require_admin
    require_license
    _vid="$(echo "$BODY" | jsonfilter -e '@.vlan_id' 2>/dev/null | tr -cd '0-9')"
    vlan_remove "$_vid" >/dev/null 2>&1 || json_reply "400 Bad Request" '{"error":"Failed to remove VLAN"}'
    json_reply "200 OK" "{\"ok\":true,\"vlan_id\":${_vid}}"
    ;;

  cloud-link)
    require_admin
    _email="$(echo "$BODY" | jsonfilter -e '@.email' 2>/dev/null | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9@._+-')"
    _pw="$(echo "$BODY" | jsonfilter -e '@.password' 2>/dev/null)"
    [ -n "$_email" ] && [ -n "$_pw" ] || json_reply "400 Bad Request" '{"error":"Cloud email and password are required"}'
    _hwid="$(license_hw_id)"
    _plat="orangepi"
    [ -f ${OPENWIFI_DIR}/platform ] && _plat="$(tr -cd 'a-z0-9-' < ${OPENWIFI_DIR}/platform)"
    _api_url="$(license_api_url)"
    _pw_esc="$(printf '%s' "$_pw" | sed 's/\\/\\\\/g; s/"/\\"/g')"
    _req_json="{\"email\":\"${_email}\",\"password\":\"${_pw_esc}\",\"hw_id\":\"${_hwid}\",\"platform\":\"${_plat}\"}"
    _resp="$(curl -sS --max-time 12 -H 'Content-Type: application/json' -d "$_req_json" "${_api_url}/api/v1/device-link" 2>/dev/null)"
    [ -n "$_resp" ] || json_reply "503 Service Unavailable" '{"error":"Unable to reach OpenPisoWiFi cloud (check WAN internet)"}'
    _ok="$(printf '%s' "$_resp" | jsonfilter -e '@.ok' 2>/dev/null)"
    if [ "$_ok" != "true" ]; then
        _err="$(printf '%s' "$_resp" | jsonfilter -e '@.error' 2>/dev/null | tr -cd 'A-Za-z0-9 .,:;()/_+-')"
        json_reply "401 Unauthorized" "{\"error\":\"${_err:-Cloud login failed}\"}"
    fi
    _cname="$(printf '%s' "$_resp" | jsonfilter -e '@.operator_name' 2>/dev/null)"
    _ckey="$(printf '%s' "$_resp" | jsonfilter -e '@.api_key' 2>/dev/null)"
    _credits="$(printf '%s' "$_resp" | jsonfilter -e '@.credits' 2>/dev/null | tr -cd '0-9')"
    _extok="$(printf '%s' "$_resp" | jsonfilter -e '@.existing_offline_token' 2>/dev/null)"
    cloud_save "$_email" "$_cname" "$_ckey" "$_pw"
    _synced="false"
    if [ -n "$_extok" ] && license_install_offline_token "$_extok"; then
        _synced="true"
    fi
    _cloud_json="$(cloud_status_json)"
    _lic_json="$(license_status_json)"
    json_reply "200 OK" "{\"ok\":true,\"credits\":${_credits:-0},\"license_synced\":${_synced},\"cloud\":${_cloud_json},\"license\":${_lic_json}}"
    ;;

  cloud-unlink)
    require_admin
    cloud_clear
    json_reply "200 OK" '{"ok":true,"cloud":{"linked":false,"email":"","name":""}}'
    ;;

  license-activate)
    require_admin
    _lkey="$(echo "$BODY" | jsonfilter -e '@.license_key' 2>/dev/null | tr -cd 'A-Za-z0-9!@#$%^&*+=_-')"
    [ -n "$_lkey" ] || json_reply "400 Bad Request" '{"error":"Enter a valid License Key (opw-...)"}'
    _hwid="$(license_hw_id)"
    _plat="orangepi"
    [ -f ${OPENWIFI_DIR}/platform ] && _plat="$(tr -cd 'a-z0-9-' < ${OPENWIFI_DIR}/platform)"
    _api_url="$(license_api_url)"
    _req_json="{\"license_key\":\"${_lkey}\",\"hw_id\":\"${_hwid}\",\"platform\":\"${_plat}\"}"
    _cerr_file="${RUN_DIR:-/tmp}/curl.err.$$"
    _resp="$(curl -sS --max-time 12 -H 'Content-Type: application/json' -d "$_req_json" "${_api_url}/api/v1/activate-key" 2>"$_cerr_file")"
    _cerr="$(tr -cd 'A-Za-z0-9 .,:;()/_+-' < "$_cerr_file" 2>/dev/null | cut -c1-120)"
    rm -f "$_cerr_file"
    [ -n "$_resp" ] || json_reply "503 Service Unavailable" "{\"error\":\"Unable to reach license server${_cerr:+: $_cerr}\"}"
    _ok="$(printf '%s\n' "$_resp" | jsonfilter -e '@.ok' 2>/dev/null)"
    if [ "$_ok" != "true" ]; then
        _err="$(printf '%s\n' "$_resp" | jsonfilter -e '@.error' 2>/dev/null | tr -cd 'A-Za-z0-9 .,:;()/_+-')"
        if [ -z "$_err" ]; then
            _snip="$(printf '%s' "$_resp" | tr -cd 'A-Za-z0-9 .,:;()/_+-' | cut -c1-120)"
            _err="License key rejected (${_snip:-empty response})"
        fi
        json_reply "402 Payment Required" "{\"error\":\"${_err}\"}"
    fi
    _off_tok="$(printf '%s\n' "$_resp" | jsonfilter -e '@.offline_token' 2>/dev/null)"
    if ! license_install_offline_token "$_off_tok"; then
        json_reply "400 Bad Request" '{"error":"License signature verification failed"}'
    fi
    _lic_json="$(license_status_json)"
    json_reply "200 OK" "{\"ok\":true,\"license\":${_lic_json}}"
    ;;

  license-install-offline)
    require_admin
    _tok="$(echo "$BODY" | jsonfilter -e '@.token' 2>/dev/null)"
    [ -n "$_tok" ] || json_reply "400 Bad Request" '{"error":"Offline license token required"}'
    license_install_offline_token "$_tok"
    _rc=$?
    case "$_rc" in
      0)
        _lic_json="$(license_status_json)"
        json_reply "200 OK" "{\"ok\":true,\"license\":${_lic_json}}"
        ;;
      4) json_reply "400 Bad Request" '{"error":"License Hardware ID does not match this device"}' ;;
      5) json_reply "400 Bad Request" '{"error":"License token is already expired"}' ;;
      *) json_reply "400 Bad Request" '{"error":"Invalid or tampered license signature"}' ;;
    esac
    ;;

  check-update)
    require_admin
    _cur="dev"
    [ -f ${OPENWIFI_DIR}/version ] && _cur="$(tr -cd 'A-Za-z0-9._-' < ${OPENWIFI_DIR}/version)"
    _raw="$(curl -sf --max-time 8 -H 'User-Agent: OpenPisoWiFi' 'https://api.github.com/repos/gabrieljohnrg01/open-pisowifi/commits/main' 2>/dev/null)"
    [ -n "$_raw" ] || json_reply "503 Service Unavailable" '{"error":"Unable to reach update server (check WAN internet)"}'
    _sha="$(printf '%s\n' "$_raw" | jsonfilter -e '@.sha' 2>/dev/null | cut -c1-7 | tr -cd 'a-f0-9')"
    _msg="$(printf '%s\n' "$_raw" | jsonfilter -e '@.commit.message' 2>/dev/null | head -n1 | tr -cd 'A-Za-z0-9 .,:;()/_+-')"
    [ -n "$_sha" ] || json_reply "502 Bad Gateway" '{"error":"Invalid response from update server"}'
    _utd="false"
    [ "$_cur" = "$_sha" ] && _utd="true"
    json_reply "200 OK" "{\"ok\":true,\"current\":\"${_cur}\",\"latest\":\"${_sha}\",\"up_to_date\":${_utd},\"message\":\"${_msg}\"}"
    ;;

  *)
    json_reply "400 Bad Request" '{"error":"Unknown admin action"}'
    ;;
esac
