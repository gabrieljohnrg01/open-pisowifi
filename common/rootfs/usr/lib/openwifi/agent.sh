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
COINBOX_STATUS_FILE="${RUN_DIR}/coinbox.online"

check_wan() {
    if ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then
        echo "1" > "$WAN_STATUS_FILE"
    else
        echo "0" > "$WAN_STATUS_FILE"
    fi
}

check_coinbox() {
    _plat="orangepi"
    [ -f /etc/openwifi/platform ] && _plat="$(tr -cd 'a-z0-9-' < /etc/openwifi/platform)"
    if [ "$_plat" = "orangepi" ]; then
        if pidof gpiomon >/dev/null 2>&1; then
            echo "1" > "$COINBOX_STATUS_FILE"
        else
            echo "0" > "$COINBOX_STATUS_FILE"
        fi
    else
        # Router edition: require a NodeMCU heartbeat within the last 90 seconds
        _now="$(now_ts)"
        _ok="0"
        for _hb in "${RUN_DIR}"/coinbox_*.hb; do
            [ -f "$_hb" ] || continue
            _ts="$(awk '{print $5}' "$_hb" 2>/dev/null)"
            if [ -n "$_ts" ] && [ $((_now - _ts)) -le 90 ]; then
                _ok="1"
                break
            fi
        done
        echo "$_ok" > "$COINBOX_STATUS_FILE"
    fi
}

CAPTIVE_DNS_PID="${RUN_DIR}/captive-dns.pid"

ensure_captive_dns() {
    if [ -f "$CAPTIVE_DNS_PID" ] && kill -0 "$(cat "$CAPTIVE_DNS_PID" 2>/dev/null)" 2>/dev/null; then
        return 0
    fi
    # Wildcard DNS responder on port 5353 for UNAUTHENTICATED clients only:
    # --local=/#/ + --filter-AAAA prevents DNS REFUSED on IPv6 AAAA queries so Android/iOS
    # captive probes ALWAYS get a clean 10.0.0.1 answer and pop up "Sign in to Wi-Fi network".
    dnsmasq \
        --port=5353 \
        --bind-interfaces \
        --listen-address=10.0.0.1 \
        --listen-address=127.0.0.1 \
        --no-resolv \
        --no-hosts \
        --local=/#/ \
        --filter-AAAA \
        --address=/#/10.0.0.1 \
        --cache-size=0 \
        --pid-file="$CAPTIVE_DNS_PID" 2>/dev/null || true
}

main() {
    store_init
    meta_cache_rebuild
    fw_ensure_table
    ensure_captive_dns
    shaping_init
    fw_set_antitether "$(cfg_get '@.anti_tether' 'true')"
    fw_set_antivpn "$(cfg_get '@.anti_vpn' 'true')"
    shield_apply "$(cfg_get '@.adult_shield' 'false')"
    check_wan
    check_coinbox
    fw_refresh_walled_garden
    restore_sessions

    log "OpenPisoWiFi agent started"
    _tick=0
    while true; do
        tick_sessions
        _tick=$((_tick + 1))
        # Every 15s (3 * 5s): self-heal captive DNS/nftables + check WAN & coinbox
        if [ $((_tick % 3)) -eq 0 ]; then
            fw_ensure_table
            ensure_captive_dns
            check_wan
            check_coinbox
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
