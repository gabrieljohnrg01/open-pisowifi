#!/bin/sh
# OpenPisoWiFi Direct Orange Pi GPIO Coin Acceptor Daemon
# Verified for OpenWrt 24.10.5 libgpiod v2.1.3 (`gpiomon` + `gpioset` with -c <chip>).
#
# Default Orange Pi One / PC (Allwinner H3) 40-pin header mapping:
#   GPIO_CHIP      = gpiochip0
#   COIN_PULSE_PIN = 12 (PA12 / Physical Pin 3 — connect coin acceptor COIN wire)
#   COIN_RELAY_PIN = 11 (PA11 / Physical Pin 5 — 5V relay controlling 12V coin slot power)

. /usr/lib/openwifi/store.sh
# Load user GPIO overrides BEFORE applying defaults
[ -f /etc/openwifi/gpio.conf ] && . /etc/openwifi/gpio.conf

GPIO_CHIP="${GPIO_CHIP:-gpiochip0}"
PULSE_LINE="${COIN_PULSE_PIN:-12}"
RELAY_LINE="${COIN_RELAY_PIN:-11}"
RELAY_ACTIVE_HIGH="${COIN_RELAY_ACTIVE_HIGH:-1}"
COIN_POWERCUT="${COIN_POWERCUT:-1}"
COIN_BOOT_IGNORE_SEC="${COIN_BOOT_IGNORE_SEC:-2}"
RELAY_ON_FILE="${RUN_DIR}/relay_on.ts"
RELAY_HOLD_PID=""

log() {
    logger -t openwifi-coingpio "$*" 2>/dev/null || echo "openwifi-coingpio: $*"
}

# In libgpiod v2, gpioset holds the line value for the lifetime of the process.
set_relay() {
    _on="$1"
    command -v gpioset >/dev/null 2>&1 || return 0
    if [ -n "$RELAY_HOLD_PID" ]; then
        kill "$RELAY_HOLD_PID" 2>/dev/null || true
        wait "$RELAY_HOLD_PID" 2>/dev/null || true
        RELAY_HOLD_PID=""
    fi
    if [ "$_on" = "1" ]; then
        _val="$RELAY_ACTIVE_HIGH"
    else
        [ "$RELAY_ACTIVE_HIGH" = "1" ] && _val=0 || _val=1
    fi
    gpioset -c "$GPIO_CHIP" "${RELAY_LINE}=${_val}" >/dev/null 2>&1 &
    RELAY_HOLD_PID=$!
}

relay_watcher() {
    if [ "$COIN_POWERCUT" = "0" ]; then
        set_relay 1
        log "Coin-slot powercut disabled — relay held ON"
        trap 'if [ -n "$RELAY_HOLD_PID" ]; then kill "$RELAY_HOLD_PID" 2>/dev/null; fi; exit 0' INT TERM
        while true; do sleep 30; done
    fi

    _prev="0"
    set_relay 0
    trap 'if [ -n "$RELAY_HOLD_PID" ]; then kill "$RELAY_HOLD_PID" 2>/dev/null; fi; exit 0' INT TERM
    while true; do
        slot_read
        _now="$(now_ts)"
        if [ -n "$SLOT_MAC" ] && [ "${SLOT_EXPIRES:-0}" -gt "$_now" ]; then
            _want="1"
        else
            _want="0"
        fi
        if [ "$_want" != "$_prev" ]; then
            if [ "$_want" = "1" ]; then
                now_ts > "$RELAY_ON_FILE"
            else
                rm -f "$RELAY_ON_FILE"
            fi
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
    echo "1" > "${RUN_DIR}/coinbox.online"

    # libgpiod v2 syntax: -p 5ms catches FAST (20ms), MED (50ms), and SLOW (100ms) coin acceptors
    gpiomon -c "$GPIO_CHIP" -e falling -b pull-up -p 5ms -F "%S" "$PULSE_LINE" 2>/dev/null | while read -r _sec; do
        [ -n "$_sec" ] || continue
        _now="$(now_ts)"
        # Ignore coin-acceptor power-on glitch pulse for first COIN_BOOT_IGNORE_SEC after relay turns ON
        if [ -f "$RELAY_ON_FILE" ]; then
            _on_ts="$(cat "$RELAY_ON_FILE" 2>/dev/null || echo 0)"
            if [ $((_now - _on_ts)) -lt "$COIN_BOOT_IGNORE_SEC" ]; then
                log "Ignored power-on glitch pulse (${_now} - ${_on_ts} < ${COIN_BOOT_IGNORE_SEC}s)"
                continue
            fi
        fi
        slot_read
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
    echo "0" > "${RUN_DIR}/coinbox.online"
    relay_watcher &
    RELAY_PID=$!
    trap 'echo "0" > "${RUN_DIR}/coinbox.online"; kill "$RELAY_PID" 2>/dev/null; exit 0' INT TERM
    pulse_listener
    echo "0" > "${RUN_DIR}/coinbox.online"
    kill "$RELAY_PID" 2>/dev/null || true
}

main
