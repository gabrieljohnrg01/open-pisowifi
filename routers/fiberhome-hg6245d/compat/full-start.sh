#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")" && pwd -P)
export OPENWIFI_STATE=${OPENWIFI_STATE:-/var/run/openwifi-rp2725-full}
# The stock mount script identifies /fhconf as the writable data volume.
# Keep the application in its own directory and use RAM when no usable data mount exists.
if [ -n "${OPENWIFI_FULL_DATA:-}" ]; then
    OPENWIFI_DIR=$OPENWIFI_FULL_DATA
else
    OPENWIFI_DIR=/var/run/openwifi-rp2725-full-data
    if awk '$2=="/fhconf" && $4 ~ /(^|,)rw(,|$)/ {ok=1} END {exit !ok}' /proc/mounts; then
        available=$(df -k /fhconf | awk 'NR>1 {print $4; exit}')
        case "$available" in
            ''|*[!0-9]*) ;;
            *) if [ -d /fhconf/openpisowifi ] || [ "$available" -ge 2048 ]; then OPENWIFI_DIR=/fhconf/openpisowifi; fi;;
        esac
    fi
fi
case "$OPENWIFI_DIR" in /*) ;; *) echo 'Application storage must be an absolute path.' >&2; exit 2;; esac
[ ! -L "$OPENWIFI_DIR" ] || { echo 'Application storage must be a directory.' >&2; exit 2; }
export OPENWIFI_DIR
export OPENWIFI_BIND=${OPENWIFI_BIND:-127.0.0.1}
export OPENWIFI_PORT=${OPENWIFI_PORT:-8790}

initialize() {
    umask 077
    mkdir -p "$OPENWIFI_DIR" "$OPENWIFI_STATE"
    if [ ! -f "$OPENWIFI_DIR/config.json" ]; then
        password=$(dd if=/dev/urandom bs=16 count=1 2>/dev/null | od -x | awk 'NF>1 {for(i=2;i<=NF;i++) printf "%s", $i}' | tr 'A-F' 'a-f')
        [ "${#password}" -eq 32 ] || exit 1
        sed "s/__ADMIN_PASSWORD__/$password/g" "$root/etc/openwifi/config.default.json" > "$OPENWIFI_DIR/config.json.tmp"
        mv "$OPENWIFI_DIR/config.json.tmp" "$OPENWIFI_DIR/config.json"
    fi
    cp "$root/etc/openwifi/platform" "$OPENWIFI_DIR/platform"
    cmp -s "$root/etc/openwifi/license.pub" "$OPENWIFI_DIR/license.pub" || cp "$root/etc/openwifi/license.pub" "$OPENWIFI_DIR/license.pub"
    if [ -r /var/run/openwifi-uplink/online ]; then cp /var/run/openwifi-uplink/online "$OPENWIFI_STATE/wan.online"; elif [ ! -f "$OPENWIFI_STATE/wan.online" ]; then printf '0\n' > "$OPENWIFI_STATE/wan.online"; fi
    [ -f "$OPENWIFI_STATE/coinbox.online" ] || printf '0\n' > "$OPENWIFI_STATE/coinbox.online"
}
guest_settings() {
    export OPENWIFI_BIND=10.0.0.1 OPENWIFI_PORT=8790 OPENWIFI_GUEST_ONLY=1
    export OPENWIFI_PID_FILE="$OPENWIFI_STATE/guest.pid"
    export OPENWIFI_START_LOCK="$OPENWIFI_STATE/guest.lock"
}
coinbox_settings() {
    export OPENWIFI_BIND=10.0.0.1 OPENWIFI_PORT=9000 OPENWIFI_COINBOX_ONLY=1
    export OPENWIFI_PID_FILE="$OPENWIFI_STATE/coinbox.pid"
    export OPENWIFI_START_LOCK="$OPENWIFI_STATE/coinbox.lock"
}
worker_running() {
    [ -r "$OPENWIFI_STATE/worker.pid" ] || return 1
    IFS= read -r worker_pid < "$OPENWIFI_STATE/worker.pid" || return 1
    case "$worker_pid" in ''|*[!0-9]*|0|1) return 1;; esac
    [ -r "/proc/$worker_pid/cmdline" ] && tr '\000' '\n' < "/proc/$worker_pid/cmdline" | grep -qxF "$root/usr/lib/openwifi/session-worker.sh"
}
case "${1:-start}" in
    start) initialize; exec "$root/etc/init.d/openwifi-agent" start;;
    stop|status) exec "$root/etc/init.d/openwifi-agent" "$1";;
    guest-start) initialize; guest_settings; exec "$root/etc/init.d/openwifi-agent" start;;
    guest-stop) guest_settings; exec "$root/etc/init.d/openwifi-agent" stop;;
    guest-status) guest_settings; exec "$root/etc/init.d/openwifi-agent" status;;
    coinbox-start) initialize; coinbox_settings; exec "$root/etc/init.d/openwifi-agent" start;;
    coinbox-stop) coinbox_settings; exec "$root/etc/init.d/openwifi-agent" stop;;
    coinbox-status) coinbox_settings; exec "$root/etc/init.d/openwifi-agent" status;;
    worker-start)
        initialize
        if worker_running; then echo 'Session worker already running.'; exit; fi
        /bin/sh "$root/usr/lib/openwifi/session-worker.sh" </dev/null >> "$OPENWIFI_STATE/worker.log" 2>&1 &
        worker_pid=$!
        printf '%s\n' "$worker_pid" > "$OPENWIFI_STATE/worker.pid"
        sleep 1
        worker_running || { echo 'Session worker failed to start.' >&2; exit 1; }
        ;;
    worker-stop)
        if worker_running; then kill "$worker_pid"; fi
        rm -f "$OPENWIFI_STATE/worker.pid"
        ;;
    data-dir) printf '%s\n' "$OPENWIFI_DIR";;
    credentials)
        [ -r "$OPENWIFI_DIR/config.json" ] || { echo 'Start the full service first.' >&2; exit 1; }
        /bin/sh "$root/usr/lib/openwifi/bin/jsonfilter" -i "$OPENWIFI_DIR/config.json" -e '@.admin_password';;
    *) echo 'Usage: start.sh {start|stop|status|guest-start|guest-stop|guest-status|worker-start|worker-stop|data-dir|credentials}' >&2; exit 2;;
esac
