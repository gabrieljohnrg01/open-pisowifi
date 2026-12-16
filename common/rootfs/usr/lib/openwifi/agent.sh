#!/bin/sh
# OpenPisoWiFi main background daemon
# - Restores active sessions into nftables & tc on boot
# - Enforces session expiry and per-client data caps every 5 seconds
# - Refreshes walled-garden IPs and runs WireGuard watchdog periodically

. /usr/lib/openwifi/store.sh
. /usr/lib/openwifi/firewall.sh
. /usr/lib/openwifi/shaping.sh
. /usr/lib/openwifi/watchdog.sh

log() {
    logger -t openwifi-agent "$*" 2>/dev/null || echo "openwifi-agent: $*"
}

restore_sessions() {
    _now="$(now_ts)"
    _count=0
    for _sf in "${SESSIONS_DIR}"/*.sess; do
        [ -f "$_sf" ] || continue
        # shellcheck disable=SC1090
        . "$_sf"
        if [ "$STATE" = "active" ]; then
            _rem=$((EXPIRES_AT - _now))
            if [ "$_rem" -gt 0 ]; then
                fw_allow_mac "$MAC" "$_rem"
                [ -n "$IP" ] && shaping_set_client "$IP" "$DOWN_KBPS" "$UP_KBPS"
                _count=$((_count + 1))
            else
                fw_block_mac "$MAC" "$IP"
                [ -n "$IP" ] && shaping_clear_client "$IP"
                session_delete "$MAC"
            fi
        fi
    done
    log "Restored ${_count} active session(s)"
}

tick_sessions() {
    _now="$(now_ts)"
    for _sf in "${SESSIONS_DIR}"/*.sess; do
        [ -f "$_sf" ] || continue
        # shellcheck disable=SC1090
        . "$_sf"
        [ "$STATE" = "active" ] || continue

        _rem=$((EXPIRES_AT - _now))
        _expired=0

        if [ "$_rem" -le 0 ]; then
            _expired=1
            _reason="time"
        elif [ "${DATA_CAP_BYTES:-0}" -gt 0 ]; then
            _cur="$(fw_mac_bytes "$MAC")"
            _total=$(( ${BYTES_USED:-0} + ${_cur:-0} ))
            if [ "$_total" -ge "$DATA_CAP_BYTES" ]; then
                _expired=1
                _reason="datacap"
            fi
        fi

        if [ "$_expired" -eq 1 ]; then
            log "Session expired (${_reason}): ${MAC} (${IP})"
            fw_block_mac "$MAC" "$IP"
            [ -n "$IP" ] && shaping_clear_client "$IP"
            session_delete "$MAC"
        fi
    done
}

WAN_STATUS_FILE="${RUN_DIR}/wan.online"

check_wan() {
    if ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
        echo "1" > "$WAN_STATUS_FILE"
    else
        echo "0" > "$WAN_STATUS_FILE"
    fi
}

main() {
    store_init
    fw_ensure_table
    shaping_init
    fw_set_antitether "$(cfg_get '@.anti_tether' 'true')"
    shield_apply "$(cfg_get '@.adult_shield' 'false')"
    check_wan
    fw_refresh_walled_garden
    restore_sessions

    log "OpenPisoWiFi agent started"
    _tick=0
    while true; do
        tick_sessions
        _tick=$((_tick + 1))
        # Every 15s (3 * 5s): check WAN internet availability
        if [ $((_tick % 3)) -eq 0 ]; then
            check_wan
        fi
        # Every 60s (12 * 5s): check WireGuard watchdog
        if [ $((_tick % 12)) -eq 0 ]; then
            watchdog_wg_check
        fi
        # Every 5m (60 * 5s): refresh walled-garden IPs
        if [ $((_tick % 60)) -eq 0 ]; then
            fw_refresh_walled_garden
        fi
        sleep 5
    done
}

main
