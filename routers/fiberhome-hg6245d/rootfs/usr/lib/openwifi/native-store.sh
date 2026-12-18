#!/bin/sh
# POSIX file-backed store for the native FiberHome application plane.
# No UCI, jsonfilter, nftables, iptables or OpenWrt runtime dependencies.

OPENWIFI_HOME="${OPENWIFI_HOME:-/fhconf/data/openwifi}"
OPENWIFI_DATA_DIR="${OPENWIFI_DATA_DIR:-${OPENWIFI_HOME}/data}"
OPENWIFI_RUN_DIR="${OPENWIFI_RUN_DIR:-/var/run/openwifi}"
SESSIONS_DIR="${OPENWIFI_DATA_DIR}/sessions"
VOUCHERS_DIR="${OPENWIFI_DATA_DIR}/vouchers"
SALES_LOG="${OPENWIFI_DATA_DIR}/sales.csv"
SLOT_FILE="${OPENWIFI_RUN_DIR}/slot.state"

ow_now() { date +%s; }
ow_mac() { printf '%s' "$1" | tr 'A-F' 'a-f' | tr -cd '0-9a-f:'; }
ow_key() { ow_mac "$1" | tr ':' '_'; }
ow_num() { printf '%s' "$1" | tr -cd '0-9'; }
ow_ip() { printf '%s' "$1" | tr -cd '0-9.'; }
ow_session_file() { printf '%s/%s.sess\n' "$SESSIONS_DIR" "$(ow_key "$1")"; }

ow_store_init() {
    mkdir -p "$SESSIONS_DIR" "$VOUCHERS_DIR" "$OPENWIFI_RUN_DIR" || return 1
    [ -f "$SALES_LOG" ] || printf 'timestamp,mac,source,pesos,minutes,note\n' > "$SALES_LOG"
    chmod 700 "$OPENWIFI_HOME" "$OPENWIFI_DATA_DIR" "$SESSIONS_DIR" "$VOUCHERS_DIR" "$OPENWIFI_RUN_DIR" 2>/dev/null || true
}

ow_session_write() {
    _mac="$(ow_mac "$1")"; _ip="$(ow_ip "$2")"; _state="$3"
    _exp="$(ow_num "$4")"; _rem="$(ow_num "$5")"; _down="$(ow_num "$6")"
    _up="$(ow_num "$7")"; _cap="$(ow_num "$8")"; _used="$(ow_num "$9")"
    [ "${#_mac}" -eq 17 ] || return 1
    case "$_state" in active|paused) ;; *) return 1 ;; esac
    _file="$(ow_session_file "$_mac")"; _tmp="${_file}.tmp.$$"
    printf 'MAC=%s\nIP=%s\nSTATE=%s\nEXPIRES_AT=%s\nREMAINING_SEC=%s\nDOWN_KBPS=%s\nUP_KBPS=%s\nDATA_CAP_BYTES=%s\nBYTES_USED=%s\n' \
        "$_mac" "$_ip" "$_state" "${_exp:-0}" "${_rem:-0}" "${_down:-0}" "${_up:-0}" "${_cap:-0}" "${_used:-0}" > "$_tmp" || return 1
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_file"
}

# Records are written by ow_session_write with validated values and mode 0600.
ow_session_load() {
    _file="$(ow_session_file "$1")"; [ -f "$_file" ] || return 1
    MAC= IP= STATE= EXPIRES_AT=0 REMAINING_SEC=0 DOWN_KBPS=0 UP_KBPS=0 DATA_CAP_BYTES=0 BYTES_USED=0
    while IFS='=' read -r _k _v; do
        case "$_k" in
            MAC) MAC="$(ow_mac "$_v")" ;; IP) IP="$(ow_ip "$_v")" ;;
            STATE) case "$_v" in active|paused) STATE="$_v" ;; esac ;;
            EXPIRES_AT) EXPIRES_AT="$(ow_num "$_v")" ;;
            REMAINING_SEC) REMAINING_SEC="$(ow_num "$_v")" ;;
            DOWN_KBPS) DOWN_KBPS="$(ow_num "$_v")" ;; UP_KBPS) UP_KBPS="$(ow_num "$_v")" ;;
            DATA_CAP_BYTES) DATA_CAP_BYTES="$(ow_num "$_v")" ;; BYTES_USED) BYTES_USED="$(ow_num "$_v")" ;;
        esac
    done < "$_file"
    [ "${#MAC}" -eq 17 ] && [ -n "$STATE" ]
}

ow_session_remaining() {
    case "${STATE:-}" in
        active) _left=$(( ${EXPIRES_AT:-0} - $(ow_now) )); [ "$_left" -gt 0 ] || _left=0; printf '%s\n' "$_left" ;;
        paused) printf '%s\n' "${REMAINING_SEC:-0}" ;;
        *) printf '0\n' ;;
    esac
}
ow_session_delete() { rm -f "$(ow_session_file "$1")"; }

ow_slot_write() {
    _mac="$(ow_mac "$1")"; _ip="$(ow_ip "$2")"; _pesos="$(ow_num "$3")"; _exp="$(ow_num "$4")"
    _dev="$(printf '%s' "${5:-main}" | tr -cd 'A-Za-z0-9_.-')"
    [ "${#_mac}" -eq 17 ] || return 1
    _tmp="${SLOT_FILE}.tmp.$$"
    printf 'SLOT_MAC=%s\nSLOT_IP=%s\nSLOT_PESOS=%s\nSLOT_EXPIRES=%s\nSLOT_DEVICE=%s\n' \
        "$_mac" "$_ip" "${_pesos:-0}" "${_exp:-0}" "${_dev:-main}" > "$_tmp" || return 1
    chmod 600 "$_tmp" 2>/dev/null || true; mv -f "$_tmp" "$SLOT_FILE"
}
ow_slot_read() {
    SLOT_MAC= SLOT_IP= SLOT_PESOS=0 SLOT_EXPIRES=0 SLOT_DEVICE=main
    [ -f "$SLOT_FILE" ] || return 0
    while IFS='=' read -r _k _v; do
        case "$_k" in
            SLOT_MAC) SLOT_MAC="$(ow_mac "$_v")" ;; SLOT_IP) SLOT_IP="$(ow_ip "$_v")" ;;
            SLOT_PESOS) SLOT_PESOS="$(ow_num "$_v")" ;; SLOT_EXPIRES) SLOT_EXPIRES="$(ow_num "$_v")" ;;
            SLOT_DEVICE) SLOT_DEVICE="$(printf '%s' "$_v" | tr -cd 'A-Za-z0-9_.-')" ;;
        esac
    done < "$SLOT_FILE"
}
ow_slot_clear() { rm -f "$SLOT_FILE"; }

ow_sales_record() {
    _mac="$(ow_mac "$1")"; _src="$(printf '%s' "$2" | tr -cd 'A-Za-z0-9_-')"
    _pesos="$(ow_num "$3")"; _minutes="$(ow_num "$4")"; _note="$(printf '%s' "$5" | tr -cd 'A-Za-z0-9_.-')"
    printf '%s,%s,%s,%s,%s,%s\n' "$(ow_now)" "$_mac" "$_src" "${_pesos:-0}" "${_minutes:-0}" "$_note" >> "$SALES_LOG"
}

# Local session expiry only. Network enforcement is a separate adapter and stays disabled.
ow_expire_sessions() {
    _now="$(ow_now)"
    for _file in "$SESSIONS_DIR"/*.sess; do
        [ -f "$_file" ] || continue
        _base="${_file##*/}"; _mac="$(printf '%s' "${_base%.sess}" | tr '_' ':')"
        if ow_session_load "$_mac"; then
            if [ "$STATE" = active ] && [ "${EXPIRES_AT:-0}" -le "$_now" ]; then ow_session_delete "$MAC"; fi
        else rm -f "$_file"
        fi
    done
}
