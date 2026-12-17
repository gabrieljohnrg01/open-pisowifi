#!/bin/sh
# OpenPisoWiFi local-first persistent store
# Stores active/paused sessions, coin slot state, vouchers, and sales logs
# using atomic temp-file swaps under /etc/openwifi/data/.

# Paths remain identical on existing router targets unless explicitly overridden.
# FiberHome can select verified writable mounts without forking shared storage code.
OPENWIFI_DIR="${OPENWIFI_DIR:-/etc/openwifi}"
DATA_DIR="${OPENWIFI_DATA_DIR:-${OPENWIFI_DIR}/data}"
RUN_DIR="${OPENWIFI_RUN_DIR:-/var/run/openwifi}"
CONFIG_FILE="${OPENWIFI_CONFIG_FILE:-${OPENWIFI_DIR}/config.json}"
SESSIONS_DIR="${DATA_DIR}/sessions"
VOUCHERS_DIR="${DATA_DIR}/vouchers"
SALES_LOG="${DATA_DIR}/sales.csv"
SLOT_FILE="${RUN_DIR}/slot.state"
COINBOX_FILE="${RUN_DIR}/coinboxes.tab"
META_CACHE="${RUN_DIR}/portal-meta.cache"

store_init() {
    mkdir -p "$SESSIONS_DIR" "$VOUCHERS_DIR" "$RUN_DIR"
    [ -f "$SALES_LOG" ] || echo "timestamp,mac,source,pesos,minutes,note" > "$SALES_LOG"
}

# Pre-build portal title + rates JSON fragment in RAM so /cgi-bin/api never runs jsonfilter per poll
meta_cache_rebuild() {
    mkdir -p "$RUN_DIR"
    _t="$(jsonfilter -i "$CONFIG_FILE" -e '@.portal_title' 2>/dev/null)"
    [ -n "$_t" ] || _t="OpenPisoWiFi"
    _r="$(jsonfilter -i "$CONFIG_FILE" -e '@.rates' 2>/dev/null)"
    [ -n "$_r" ] || _r="[]"
    printf '"title":"%s","rates":%s' "$_t" "$_r" > "${META_CACHE}.tmp.$$" && mv "${META_CACHE}.tmp.$$" "$META_CACHE"
}

mac_key() {
    echo "$1" | tr 'A-F' 'a-f' | tr -cd '0-9a-f:' | tr ':' '_'
}

mac_norm() {
    echo "$1" | tr 'A-F' 'a-f' | tr -cd '0-9a-f:'
}

now_ts() {
    date +%s
}

# Resolve client IP -> MAC: fast /proc/net/arp read first, fallback to ip neigh
ip_to_mac() {
    _ip="$1"
    [ -n "$_ip" ] || return 1
    _mac="$(awk -v ip="$_ip" '$1==ip && $4!="00:00:00:00:00:00" {print tolower($4); exit}' /proc/net/arp 2>/dev/null)"
    if [ -z "$_mac" ]; then
        _mac="$(ip neigh show "$_ip" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="lladdr") {print tolower($(i+1)); exit}}')"
    fi
    [ ${#_mac} -eq 17 ] || return 1
    echo "$_mac"
}

# Read a simple scalar field from /etc/openwifi/config.json via jsonfilter
cfg_get() {
    _expr="$1"
    _def="$2"
    _val="$(jsonfilter -i "$CONFIG_FILE" -e "$_expr" 2>/dev/null)"
    [ -n "$_val" ] && echo "$_val" || echo "$_def"
}

# Session file format (key=value shell-safe lines):
# MAC, IP, STATE (active|paused|expired), EXPIRES_AT, REMAINING_SEC,
# DOWN_KBPS, UP_KBPS, DATA_CAP_BYTES, BYTES_USED, UPDATED_AT
session_file() {
    echo "${SESSIONS_DIR}/$(mac_key "$1").sess"
}

session_write() {
    _mac="$(mac_norm "$1")"
    _ip="$2"
    _state="$3"
    _exp="$4"
    _rem="$5"
    _down="$6"
    _up="$7"
    _cap="$8"
    _used="$9"
    _sf="$(session_file "$_mac")"
    _tmp="${_sf}.tmp.$$"
    cat > "$_tmp" <<EOF
MAC='${_mac}'
IP='${_ip}'
STATE='${_state}'
EXPIRES_AT=${_exp:-0}
REMAINING_SEC=${_rem:-0}
DOWN_KBPS=${_down:-10240}
UP_KBPS=${_up:-5120}
DATA_CAP_BYTES=${_cap:-0}
BYTES_USED=${_used:-0}
UPDATED_AT=$(now_ts)
EOF
    mv "$_tmp" "$_sf"
}

session_delete() {
    rm -f "$(session_file "$1")"
}

# Compute current remaining seconds for a loaded session
session_remaining() {
    _now="$(now_ts)"
    if [ "$STATE" = "active" ]; then
        _r=$((EXPIRES_AT - _now))
        [ "$_r" -lt 0 ] && _r=0
        echo "$_r"
    elif [ "$STATE" = "paused" ]; then
        echo "${REMAINING_SEC:-0}"
    else
        echo "0"
    fi
}

# Convert pesos to minutes/speed/cap using rates in config.json (best matching tier + proportional remainder)
rate_for_pesos() {
    _pesos="$1"
    _best_min=0
    _best_down="$(cfg_get '@.default_down_kbps' 10240)"
    _best_up="$(cfg_get '@.default_up_kbps' 5120)"
    _best_mb=0

    # Walk rates array in config.json
    _i=0
    while true; do
        _rp="$(jsonfilter -i "$CONFIG_FILE" -e "@.rates[$_i].pesos" 2>/dev/null)"
        [ -n "$_rp" ] || break
        _rm="$(jsonfilter -i "$CONFIG_FILE" -e "@.rates[$_i].minutes" 2>/dev/null)"
        _rd="$(jsonfilter -i "$CONFIG_FILE" -e "@.rates[$_i].down_kbps" 2>/dev/null)"
        _ru="$(jsonfilter -i "$CONFIG_FILE" -e "@.rates[$_i].up_kbps" 2>/dev/null)"
        _rb="$(jsonfilter -i "$CONFIG_FILE" -e "@.rates[$_i].data_mb" 2>/dev/null)"
        if [ "$_pesos" -ge "$_rp" ] && [ "$_rp" -gt 0 ]; then
            _calc=$(( (_pesos * _rm) / _rp ))
            if [ "$_calc" -ge "$_best_min" ]; then
                _best_min="$_calc"
                _best_down="${_rd:-$_best_down}"
                _best_up="${_ru:-$_best_up}"
                _best_mb="${_rb:-0}"
            fi
        fi
        _i=$((_i + 1))
    done
    [ "$_best_min" -gt 0 ] || _best_min=$((_pesos * 10))
    echo "${_best_min} ${_best_down} ${_best_up} ${_best_mb}"
}

sales_record() {
    _mac="$1"; _src="$2"; _pesos="$3"; _min="$4"; _note="$5"
    printf "%s,%s,%s,%s,%s,%s\n" "$(now_ts)" "$_mac" "$_src" "$_pesos" "$_min" "$_note" >> "$SALES_LOG"
}

# Coin slot lock: only one customer MAC holds the physical coin slot at a time
slot_read() {
    SLOT_MAC=""
    SLOT_IP=""
    SLOT_PESOS=0
    SLOT_EXPIRES=0
    SLOT_DEVICE="main"
    if [ -f "$SLOT_FILE" ]; then
        # shellcheck disable=SC1090
        . "$SLOT_FILE"
        _now="$(now_ts)"
        if [ "${SLOT_EXPIRES:-0}" -le "$_now" ] && [ "${SLOT_PESOS:-0}" -eq 0 ]; then
            rm -f "$SLOT_FILE"
            SLOT_MAC=""
            SLOT_PESOS=0
            SLOT_EXPIRES=0
        fi
    fi
}

slot_write() {
    _tmp="${SLOT_FILE}.tmp.$$"
    cat > "$_tmp" <<EOF
SLOT_MAC='${1}'
SLOT_IP='${2}'
SLOT_PESOS=${3:-0}
SLOT_EXPIRES=${4:-0}
SLOT_DEVICE='${5:-main}'
EOF
    mv "$_tmp" "$SLOT_FILE"
}

slot_clear() {
    rm -f "$SLOT_FILE"
}

# Voucher helpers: stored in /etc/openwifi/data/vouchers/<CODE>.vch
voucher_create() {
    _code="$(echo "$1" | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-')"
    _min="$2"
    _down="${3:-10240}"
    _up="${4:-5120}"
    _mb="${5:-0}"
    _pesos="${6:-0}"
    [ -n "$_code" ] || return 1
    cat > "${VOUCHERS_DIR}/${_code}.vch" <<EOF
V_CODE='${_code}'
V_MINUTES=${_min}
V_DOWN_KBPS=${_down}
V_UP_KBPS=${_up}
V_DATA_MB=${_mb}
V_PESOS=${_pesos}
V_CREATED=$(now_ts)
EOF
}
