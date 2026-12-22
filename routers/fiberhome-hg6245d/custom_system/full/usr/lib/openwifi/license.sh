#!/bin/sh
# OpenPisoWiFi Yearly License Engine (Ed25519 via OpenWrt native `usign`)
# 1 Credit = 1 Year (365 days) bound to deterministic device Hardware ID (HWID).
# Once activated, license verification runs 100% locally & offline in <5ms.

LICENSE_PUB="${OPENWIFI_DIR}/license.pub"
LICENSE_DAT="${OPENWIFI_DIR}/license.dat"
LICENSE_SIG="${OPENWIFI_DIR}/license.sig"
CLOUD_CONF="${OPENWIFI_DIR}/cloud.conf"
LICENSE_API_DEFAULT="https://open-pisowifi-license.gabrieljohnrg01.workers.dev"

cloud_load() {
    CLOUD_EMAIL=""
    CLOUD_NAME=""
    CLOUD_API_KEY=""
    CLOUD_SALT=""
    CLOUD_PASS_HASH=""
    if [ -r "$CLOUD_CONF" ]; then
        # shellcheck disable=SC1090
        . "$CLOUD_CONF" 2>/dev/null || true
    fi
}

cloud_save() {
    _ce="$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9@._+-')"
    _cn="$(printf '%s' "$2" | tr -cd 'A-Za-z0-9 ._-')"
    _ck="$(printf '%s' "$3" | tr -cd 'A-Za-z0-9_-')"
    _cp="$4"
    _salt="$(head -c 8 /dev/urandom 2>/dev/null | hexdump -ve '1/1 "%02x"' 2>/dev/null || date +%s)"
    _hash="$(printf '%s:%s' "$_salt" "$_cp" | sha256sum 2>/dev/null | awk '{print $1}')"
    mkdir -p "$OPENWIFI_DIR"
    _tmp="${CLOUD_CONF}.tmp.$$"
    cat > "$_tmp" <<EOF
CLOUD_EMAIL='${_ce}'
CLOUD_NAME='${_cn}'
CLOUD_API_KEY='${_ck}'
CLOUD_SALT='${_salt}'
CLOUD_PASS_HASH='${_hash}'
EOF
    chmod 600 "$_tmp"
    mv "$_tmp" "$CLOUD_CONF"
}

cloud_clear() {
    rm -f "$CLOUD_CONF"
}

cloud_verify_login() {
    _u="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
    _p="$2"
    cloud_load
    [ -n "$CLOUD_EMAIL" ] && [ -n "$CLOUD_PASS_HASH" ] || return 1
    [ "$_u" = "$CLOUD_EMAIL" ] || return 1
    _calc="$(printf '%s:%s' "$CLOUD_SALT" "$_p" | sha256sum 2>/dev/null | awk '{print $1}')"
    [ -n "$_calc" ] && [ "$_calc" = "$CLOUD_PASS_HASH" ]
}

cloud_status_json() {
    cloud_load
    if [ -n "$CLOUD_EMAIL" ] && [ -n "$CLOUD_API_KEY" ]; then
        printf '{"linked":true,"email":"%s","name":"%s"}' "$CLOUD_EMAIL" "$CLOUD_NAME"
    else
        printf '{"linked":false,"email":"","name":""}'
    fi
}

license_api_url() {
    _u="$(cfg_get '@.license_api_url' '' 2>/dev/null)"
    [ -n "$_u" ] && echo "$_u" || echo "$LICENSE_API_DEFAULT"
}

# Deterministic 16-char Hardware ID: OPW-XXXX-XXXX-XXXX
license_hw_id() {
    _raw=""
    for _p in /sys/class/net/eth0/address /sys/class/net/br-lan/address /sys/class/net/wan/address; do
        if [ -r "$_p" ]; then
            _m="$(tr -cd '0-9a-fA-F:' < "$_p" | tr 'a-f' 'A-F')"
            if [ -n "$_m" ] && [ "$_m" != "00:00:00:00:00:00" ]; then
                _raw="$_m"
                break
            fi
        fi
    done
    if [ -r /proc/device-tree/serial-number ]; then
        _ser="$(tr -cd '0-9A-Za-z' < /proc/device-tree/serial-number)"
        [ -n "$_ser" ] && _raw="${_raw}|${_ser}"
    fi
    [ -n "$_raw" ] || _raw="$(cat /etc/machine-id 2>/dev/null || hostname)"
    _h="$(printf '%s' "openpisowifi-v1|${_raw}" | sha256sum 2>/dev/null | awk '{print toupper(substr($1,1,12))}')"
    [ ${#_h} -eq 12 ] || _h="000000000000"
    printf 'OPW-%s-%s-%s\n' "$(echo "$_h" | cut -c1-4)" "$(echo "$_h" | cut -c5-8)" "$(echo "$_h" | cut -c9-12)"
}

# Verify signature + HWID match + yearly expiration.
# Sets global LIC_ACTIVE (true|false), LIC_EXPIRED (true|false), LIC_OPERATOR, LIC_ISSUED_AT, LIC_EXPIRES_AT, LIC_DAYS_LEFT
license_load() {
    LIC_HWID="$(license_hw_id)"
    LIC_ACTIVE="false"
    LIC_EXPIRED="false"
    LIC_OPERATOR=""
    LIC_ISSUED_AT=0
    LIC_EXPIRES_AT=0
    LIC_DAYS_LEFT=0

    [ -r "$LICENSE_PUB" ] && [ -r "$LICENSE_DAT" ] && [ -r "$LICENSE_SIG" ] || return 1
    command -v usign >/dev/null 2>&1 || return 1

    usign -V -q -p "$LICENSE_PUB" -m "$LICENSE_DAT" -x "$LICENSE_SIG" 2>/dev/null || return 1

    HW_ID=""; OPERATOR=""; ISSUED_AT=0; EXPIRES_AT=0
    # shellcheck disable=SC1090
    . "$LICENSE_DAT" 2>/dev/null || return 1

    [ "$HW_ID" = "$LIC_HWID" ] || return 1
    LIC_OPERATOR="$OPERATOR"
    LIC_ISSUED_AT="${ISSUED_AT:-0}"
    LIC_EXPIRES_AT="${EXPIRES_AT:-0}"

    _now="$(date +%s)"
    if [ "${LIC_EXPIRES_AT:-0}" -gt "$_now" ]; then
        LIC_ACTIVE="true"
        LIC_DAYS_LEFT=$(( (LIC_EXPIRES_AT - _now + 86399) / 86400 ))
        return 0
    else
        LIC_EXPIRED="true"
        return 1
    fi
}

license_is_valid() {
    license_load >/dev/null 2>&1
}

license_status_json() {
    license_load >/dev/null 2>&1 || true
    printf '{"active":%s,"expired":%s,"plan":"yearly","hw_id":"%s","operator":"%s","issued_at":%s,"expires_at":%s,"days_left":%s}' \
        "$LIC_ACTIVE" "$LIC_EXPIRED" "$LIC_HWID" "$LIC_OPERATOR" "$LIC_ISSUED_AT" "$LIC_EXPIRES_AT" "$LIC_DAYS_LEFT"
}

# Verify and atomically install raw license payload + signature strings
license_install_raw() {
    _dat_txt="$1"
    _sig_txt="$2"
    [ -n "$_dat_txt" ] && [ -n "$_sig_txt" ] || return 1
    [ -r "$LICENSE_PUB" ] || return 2
    command -v usign >/dev/null 2>&1 || return 2

    _tdat="${OPENWIFI_RUN_DIR:-/tmp}/openwifi-lic.dat.$$"
    _tsig="${OPENWIFI_RUN_DIR:-/tmp}/openwifi-lic.sig.$$"
    printf '%s' "$_dat_txt" > "$_tdat"
    printf '%s' "$_sig_txt" > "$_tsig"

    if ! usign -V -q -p "$LICENSE_PUB" -m "$_tdat" -x "$_tsig" 2>/dev/null; then
        rm -f "$_tdat" "$_tsig"
        return 3
    fi

    HW_ID=""; EXPIRES_AT=0
    # shellcheck disable=SC1090
    . "$_tdat" 2>/dev/null || { rm -f "$_tdat" "$_tsig"; return 3; }

    _my_hwid="$(license_hw_id)"
    if [ "$HW_ID" != "$_my_hwid" ]; then
        rm -f "$_tdat" "$_tsig"
        return 4
    fi

    _now="$(date +%s)"
    if [ "${EXPIRES_AT:-0}" -le "$_now" ]; then
        rm -f "$_tdat" "$_tsig"
        return 5
    fi

    mkdir -p "$OPENWIFI_DIR"
    mv "$_tdat" "$LICENSE_DAT"
    mv "$_tsig" "$LICENSE_SIG"
    chmod 644 "$LICENSE_DAT" "$LICENSE_SIG"
    return 0
}

# Decode and install single-line offline token: OPW1.<base64(dat)>.<base64(sig)>
license_install_offline_token() {
    _tok="$(printf '%s' "$1" | tr -d ' \r\n\t')"
    case "$_tok" in
      OPW1.*.*) ;;
      *) return 1 ;;
    esac
    _rest="${_tok#OPW1.}"
    _dat_b64="${_rest%%.*}"
    _sig_b64="${_rest#*.}"
    [ -n "$_dat_b64" ] && [ -n "$_sig_b64" ] || return 1

    _tdat="${OPENWIFI_RUN_DIR:-/tmp}/openwifi-off.dat.$$"
    _tsig="${OPENWIFI_RUN_DIR:-/tmp}/openwifi-off.sig.$$"
    printf '%s' "$_dat_b64" | base64 -d > "$_tdat" 2>/dev/null || { rm -f "$_tdat" "$_tsig"; return 1; }
    printf '%s' "$_sig_b64" | base64 -d > "$_tsig" 2>/dev/null || { rm -f "$_tdat" "$_tsig"; return 1; }

    if ! usign -V -q -p "$LICENSE_PUB" -m "$_tdat" -x "$_tsig" 2>/dev/null; then
        rm -f "$_tdat" "$_tsig"
        return 3
    fi

    HW_ID=""; EXPIRES_AT=0
    # shellcheck disable=SC1090
    . "$_tdat" 2>/dev/null || { rm -f "$_tdat" "$_tsig"; return 3; }

    if [ "$HW_ID" != "$(license_hw_id)" ]; then
        rm -f "$_tdat" "$_tsig"
        return 4
    fi
    if [ "${EXPIRES_AT:-0}" -le "$(date +%s)" ]; then
        rm -f "$_tdat" "$_tsig"
        return 5
    fi

    mkdir -p "$OPENWIFI_DIR"
    mv "$_tdat" "$LICENSE_DAT"
    mv "$_tsig" "$LICENSE_SIG"
    chmod 644 "$LICENSE_DAT" "$LICENSE_SIG"
    return 0
}
