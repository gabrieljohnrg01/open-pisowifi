#!/bin/sh

state=${OPENWIFI_STATE:-/var/run/openwifi}

clock_seconds() {
    if IFS='. ' read -r seconds rest < /proc/uptime 2>/dev/null; then
        printf '%s\n' "$seconds"
    else
        date +%s
    fi
}

valid_code() {
    [ "${#1}" -eq 32 ] || return 1
    case "$1" in *[!0123456789abcdef]*) return 1;; esac
}

open_store() {
    umask 077
    mkdir -p "$state/vouchers" "$state/sessions"
    exec 8>"$state/store.lock"
    flock -x 8
}

prune_sessions() {
    for entry in "$state/sessions/"*; do
        [ -f "$entry" ] || continue
        { IFS= read -r ignored_duration && IFS= read -r until; } < "$entry" || continue
        if [ "$until" -le "$1" ]; then rm -f "$entry"; fi
    done
}

create_voucher() {
    code=$(dd if=/dev/urandom bs=16 count=1 2>/dev/null | od -x |
        awk 'NF > 1 { for (i = 2; i <= NF; i++) printf "%s", $i }' | tr 'A-F' 'a-f')
    valid_code "$code" || return 1
    [ ! -e "$state/vouchers/$code" ] && [ ! -e "$state/sessions/$code" ] || return 1
    printf '%s\n' "$1" > "$state/vouchers/$code"
    printf '%s\n' "$code"
}

redeem_voucher() {
    valid_code "$1" && [ -f "$state/vouchers/$1" ] || return 1
    IFS= read -r duration < "$state/vouchers/$1" || return 1
    now=$(clock_seconds)
    prune_sessions "$now"
    active=$(find "$state/sessions" -type f | wc -l)
    [ "$active" -lt 128 ] || return 1
    temporary=$state/.redemption
    if printf '%s\n%s\n' "$duration" "$((now + duration))" > "$temporary" &&
        mv "$temporary" "$state/vouchers/$1" &&
        mv "$state/vouchers/$1" "$state/sessions/$1"; then
        return 0
    fi
    rm -f "$temporary"
    return 1
}

remaining() {
    valid_code "$1" && [ -f "$state/sessions/$1" ] || { echo 0; return; }
    { IFS= read -r duration && IFS= read -r expires; } < "$state/sessions/$1" || { echo 0; return; }
    seconds_left=$((expires - $(clock_seconds)))
    if [ "$seconds_left" -gt 0 ]; then echo "$seconds_left"; else echo 0; fi
}

