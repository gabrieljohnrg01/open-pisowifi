#!/bin/sh
set -eu
export OPENWIFI_ROOT=$(cd "$(dirname "$0")/../../.." && pwd -P)
export OPENWIFI_LIB_DIR="$OPENWIFI_ROOT/usr/lib/openwifi"
export OPENWIFI_DIR=${OPENWIFI_DIR:?}
export OPENWIFI_RUN_DIR=${OPENWIFI_STATE:?}
export PATH="$OPENWIFI_LIB_DIR/bin:$PATH"
. "$OPENWIFI_LIB_DIR/store.sh"
. "$OPENWIFI_LIB_DIR/firewall.sh"
. "$OPENWIFI_LIB_DIR/shaping.sh"
. "$OPENWIFI_LIB_DIR/local-upgrade.sh"
store_init

fail_closed() {
    ip link set br-opw down 2>/dev/null || true
    logger -t openwifi-rp2725 'Guest policy is unavailable; guest link stopped.'
    exit 1
}

tick() {
    fw_ready || fail_closed
    upgrade_expire || fail_closed
    local now file mac current rem live used auth ip
    now=$(now_ts)
    # Update WAN and ESP8266 coinbox online indicators
    if [ -r /var/run/openwifi-uplink/online ]; then
        cp /var/run/openwifi-uplink/online "$RUN_DIR/wan.online" 2>/dev/null || true
    fi
    _cb_ok=0
    for _hb in "$RUN_DIR"/coinbox_*.hb; do
        [ -f "$_hb" ] || continue
        _ts=$(awk -F'\t' '{print $5}' "$_hb" 2>/dev/null || echo 0)
        if [ $((now - ${_ts:-0})) -le 45 ]; then
            _cb_ok=1
            break
        fi
    done
    printf '%s\n' "$_cb_ok" > "$RUN_DIR/coinbox.online"
    # Never authorize a session using the router's unsynchronized 1970 clock.
    if [ "$now" -lt 1704067200 ]; then
        for auth in "$RP_GUEST_STATE/auth/"*; do
            [ -f "$auth" ] || continue
            mac=$(printf '%s' "${auth##*/}" | tr '_' ':')
            fw_block_mac "$mac" || fail_closed
        done
        return
    fi
    for auth in "$RP_GUEST_STATE/auth/"*; do
        [ -f "$auth" ] || continue
        mac=$(printf '%s' "${auth##*/}" | tr '_' ':')
        file=$(session_file "$mac")
        if [ ! -f "$file" ]; then fw_block_mac "$mac" || fail_closed; continue; fi
        . "$file"
        if [ "$STATE" != active ]; then fw_block_mac "$mac" "$IP" || fail_closed; fi
    done
    for file in "$SESSIONS_DIR/"*.sess; do
        [ -f "$file" ] || continue
        . "$file"
        [ "$STATE" = active ] || continue
        rem=$((EXPIRES_AT-now))
        live=$(fw_mac_bytes "$MAC")
        used=$(( ${BYTES_USED:-0}+${live:-0} ))
        if [ "$rem" -le 0 ] || { [ "${DATA_CAP_BYTES:-0}" -gt 0 ] && [ "$used" -ge "$DATA_CAP_BYTES" ]; }; then
            fw_block_mac "$MAC" "$IP" || fail_closed
            shaping_clear_client "$IP" || true
            session_delete "$MAC"
            continue
        fi
        current=$(fw_guest_ip "$MAC")
        [ -n "$current" ] || continue
        auth=$(fw_auth_file "$MAC")
        if [ "$current" != "$IP" ]; then
            fw_block_mac "$MAC" "$IP" || fail_closed
            shaping_clear_client "$IP" || true
            session_write "$MAC" "$current" active "$EXPIRES_AT" "$rem" "$DOWN_KBPS" "$UP_KBPS" "$DATA_CAP_BYTES" "$used"
            IP=$current
        fi
        if [ ! -r "$auth" ]; then
            if fw_allow_mac "$MAC" "$rem" "$IP"; then shaping_set_client "$IP" "$DOWN_KBPS" "$UP_KBPS" || true; fi
        fi
    done
}
while :; do
    (
        exec 7>"$RUN_DIR/cgi.lock"
        flock -x 7
        tick
    ) || exit 1
    sleep 5
done
