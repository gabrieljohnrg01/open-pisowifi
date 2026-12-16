#!/bin/sh
# OpenPisoWiFi Direct Orange Pi GPIO Coin Acceptor Daemon
# Uses Linux libgpiod (`gpiomon` + `gpioset`) on /dev/gpiochip0 (Linux 6.6+).
#
# Default Orange Pi One / PC (Allwinner H3) 40-pin header mapping:
#   GPIO_CHIP      = gpiochip0
#   COIN_PULSE_PIN = 12 (PA12 / Physical Pin 3 — connect coin acceptor COIN wire + 10k pull-up)
#   COIN_RELAY_PIN = 11 (PA11 / Physical Pin 5 — 5V relay module controlling 12V coin slot power)
#
# Reads active slot state from /var/run/openwifi/slot.state:
# - Keeps relay OFF whenever no customer holds the slot.
# - Turns relay ON while a customer's slot is open.
# - Counts falling-edge pulses with debounce/noise filtering and credits pesos directly.

. /usr/lib/openwifi/store.sh

GPIO_CHIP="${GPIO_CHIP:-gpiochip0}"
PULSE_LINE="${COIN_PULSE_PIN:-12}"
RELAY_LINE="${COIN_RELAY_PIN:-11}"
RELAY_ACTIVE_HIGH="${COIN_RELAY_ACTIVE_HIGH:-1}"

log() {
    logger -t openwifi-coingpio "$*" 2>/dev/null || echo "openwifi-coingpio: $*"
}

set_relay() {
    _on="$1"
    command -v gpioset >/dev/null 2>&1 || return 0
    if [ "$_on" = "1" ]; then
        _val="$RELAY_ACTIVE_HIGH"
    else
        [ "$RELAY_ACTIVE_HIGH" = "1" ] && _val=0 || _val=1
    fi
    gpioset -t0 "${GPIO_CHIP}" "${RELAY_LINE}=${_val}" 2>/dev/null || \
        gpioset "${GPIO_CHIP}" "${RELAY_LINE}=${_val}" 2>/dev/null || true
}

relay_watcher() {
    _prev="0"
    set_relay 0
    while true; do
        slot_read
        _now="$(now_ts)"
        if [ -n "$SLOT_MAC" ] && [ "${SLOT_EXPIRES:-0}" -gt "$_now" ]; then
            _want="1"
        else
            _want="0"
        fi
        if [ "$_want" != "$_prev" ]; then
            set_relay "$_want"
            log "Relay -> ${_want}"
            _prev="$_want"
        fi
        sleep 1
    done
}

pulse_listener() {
    command -v gpiomon >/dev/null 2>&1 || {
        log "gpiomon not found; GPIO pulse listener disabled"
        return 0
    }
    log "Listening for coin pulses on ${GPIO_CHIP} line ${PULSE_LINE} (relay line ${RELAY_LINE})"

    # Monitor falling edges; debounce bursts shorter than 25ms
    _last_ms=0
    gpiomon -e falling -b pull-up -F "%S %N" "$GPIO_CHIP" "$PULSE_LINE" 2>/dev/null | while read -r _sec _nsec; do
        _ms=$(( _sec * 1000 + _nsec / 1000000 ))
        _gap=$(( _ms - _last_ms ))
        _last_ms="$_ms"
        [ "$_gap" -lt 25 ] && continue

        slot_read
        _now="$(now_ts)"
        if [ -n "$SLOT_MAC" ] && [ "${SLOT_EXPIRES:-0}" -gt "$_now" ]; then
            _tout="$(cfg_get '@.slot_timeout_sec' 60)"
            _new_pesos=$(( ${SLOT_PESOS:-0} + 1 ))
            slot_write "$SLOT_MAC" "$SLOT_IP" "$_new_pesos" $((_now + _tout)) "gpio"
            log "Pulse accepted (+1 PHP, total ${_new_pesos} PHP) for ${SLOT_MAC}"
        fi
    done
}

main() {
    store_init
    # Load optional GPIO overrides from /etc/openwifi/gpio.conf
    [ -f /etc/openwifi/gpio.conf ] && . /etc/openwifi/gpio.conf
    relay_watcher &
    RELAY_PID=$!
    trap 'kill "$RELAY_PID" 2>/dev/null; set_relay 0; exit 0' INT TERM
    pulse_listener
}

main
