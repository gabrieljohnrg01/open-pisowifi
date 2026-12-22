#!/bin/sh
# Temporary, administrator-scoped access to the firmware's stock management UI.
# The stock login, upload and firmware validation remain the device's own workflow.

UPGRADE_WINDOW_SECONDS=900

upgrade_clock() { awk '{printf "%.0f\n", int($1); exit}' /proc/uptime; }
upgrade_state() { printf '%s/local-upgrade\n' "$RP_GUEST_STATE"; }
upgrade_valid_address() {
    printf '%s\n' "$1" | awk -F. 'NF==4 {for(i=1;i<=4;i++) if($i!~/^[0-9]+$/ || length($i)>3 || $i>255) exit 1; ok=1} END {exit !ok}'
}
upgrade_management_ip() {
    ip -4 addr show dev br0 | awk '$1=="inet" {split($2, a, "/"); print a[1]; exit}'
}
upgrade_client_mac() {
    awk -v ip="$1" '$1==ip && $6=="br-opw" && $3!="0x0" {print $4; exit}' /proc/net/arp
}
upgrade_management_client() {
    [ "$1" = 127.0.0.1 ] || awk -v ip="$1" '$1==ip && $6=="br0" && $3!="0x0" {ok=1} END {exit !ok}' /proc/net/arp
}
upgrade_schedule_expiration() {
    /bin/sh "$OPENWIFI_LIB_DIR/local-upgrade.sh" expire "$1" 7>&- 8>&- </dev/null >/dev/null 2>&1 &
}

upgrade_close() {
    local state client mac management expires token
    state=$(upgrade_state)
    [ -r "$state" ] || return 0
    read -r client mac management expires token < "$state" || return 1
    fw_valid_ip "$client" && fw_valid_mac "$mac" && upgrade_valid_address "$management" || return 1
    iptables -t nat -D OPWR_REDIRECT -s "$client" -d "$management" -p tcp --dport 80 -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true
    iptables -D OPWR_LOCAL -s "$client" -d "$management" -p tcp --dport 80 -m mac --mac-source "$mac" -j RETURN 2>/dev/null || true
    if iptables -t nat -C OPWR_REDIRECT -s "$client" -d "$management" -p tcp --dport 80 -m mac --mac-source "$mac" -j RETURN 2>/dev/null ||
        iptables -C OPWR_LOCAL -s "$client" -d "$management" -p tcp --dport 80 -m mac --mac-source "$mac" -j RETURN 2>/dev/null; then
        return 1
    fi
    rm -f "$state"
}

upgrade_expire() {
    local state client mac management expires token now
    state=$(upgrade_state)
    [ -r "$state" ] || return 0
    read -r client mac management expires token < "$state" || return 1
    now=$(upgrade_clock)
    case "$expires:$now" in *[!0-9:]*) return 1;; esac
    if [ "$now" -ge "$expires" ]; then upgrade_close; fi
}

upgrade_open() {
    local client=$1 management mac state expires token
    management=$(upgrade_management_ip)
    upgrade_valid_address "$management" || return 1
    # Clients on the existing management LAN can use the native updater directly.
    if ! fw_valid_ip "$client"; then
        if upgrade_management_client "$client"; then
            printf '%s\n' "$management"; return 0
        fi
        return 1
    fi
    fw_ready || return 1
    mac=$(upgrade_client_mac "$client")
    fw_valid_mac "$mac" || return 1
    upgrade_close || return 1
    state=$(upgrade_state)
    expires=$(( $(upgrade_clock) + UPGRADE_WINDOW_SECONDS ))
    token=$(dd if=/dev/urandom bs=8 count=1 2>/dev/null | od -x | awk 'NF>1 {for(i=2;i<=NF;i++) printf "%s", $i}' | tr 'A-F' 'a-f')
    [ "${#token}" -eq 16 ] || return 1
    umask 077
    printf '%s %s %s %s %s\n' "$client" "$mac" "$management" "$expires" "$token" > "$state"
    # Only the OpenPisoWiFi guest restrictions are lifted. Stock INPUT rules still evaluate the request.
    if ! iptables -t nat -I OPWR_REDIRECT 1 -s "$client" -d "$management" -p tcp --dport 80 -m mac --mac-source "$mac" -j RETURN ||
        ! iptables -I OPWR_LOCAL 1 -s "$client" -d "$management" -p tcp --dport 80 -m mac --mac-source "$mac" -j RETURN; then
        upgrade_close || true
        return 1
    fi
    upgrade_schedule_expiration "$token"
    printf '%s\n' "$management"
}

# The expiry worker below runs independently of the browser and the main session worker.
if [ "${0##*/}" = local-upgrade.sh ]; then
    [ "${1:-}" = expire ] && [ "$#" -eq 2 ] || exit 2
    . "$OPENWIFI_LIB_DIR/firewall.sh"
    token=$2
    sleep "$UPGRADE_WINDOW_SECONDS"
    exec 7>"$OPENWIFI_RUN_DIR/cgi.lock"
    flock -x 7
    state=$(upgrade_state)
    [ -r "$state" ] || exit 0
    read -r client mac management expires current_token < "$state" || exit 1
    [ "$token" = "$current_token" ] || exit 0
    upgrade_expire
fi
