#!/bin/sh
# OpenPisoWiFi FiberHome HG6245D platform adapter.
# Read-only helpers only. No interface, firewall, route, DHCP or Wi-Fi changes.

FH_PLATFORM_ID="fiberhome-hg6245d"
FH_EXPECTED_KERNEL="4.1.45"
FH_DATA_DIR="${OPENWIFI_DATA_DIR:-}"

fh_log() {
    if command -v logger >/dev/null 2>&1; then
        logger -t openwifi-fiberhome "$*"
    fi
}

fh_have() {
    command -v "$1" >/dev/null 2>&1
}

fh_kernel_release() {
    uname -r 2>/dev/null
}

fh_architecture() {
    uname -m 2>/dev/null
}

fh_platform_match() {
    _kernel="$(fh_kernel_release)"
    _cpu_match=1

    [ "$_kernel" = "$FH_EXPECTED_KERNEL" ] || return 1

    if [ -r /proc/cpuinfo ]; then
        grep -Eiq 'ARMv7|Cortex-A7|ARMv7 Processor' /proc/cpuinfo || _cpu_match=0
    else
        _cpu_match=0
    fi

    [ "$_cpu_match" -eq 1 ]
}

# Print a BusyBox applet only when it is actually compiled into this binary.
fh_busybox_has() {
    _applet="$1"
    fh_have busybox || return 1
    busybox --list 2>/dev/null | grep -qx "$_applet"
}

# Resolve an IPv4 neighbor to a MAC without changing neighbor or ARP state.
fh_ip_to_mac() {
    _ip="$1"
    [ -n "$_ip" ] || return 1
    _mac=""

    if [ -r /proc/net/arp ]; then
        _mac="$(awk -v ip="$_ip" '$1 == ip && $4 != "00:00:00:00:00:00" {print tolower($4); exit}' /proc/net/arp 2>/dev/null)"
    fi

    if [ -z "$_mac" ] && fh_have ip; then
        _mac="$(ip neigh show "$_ip" 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i=="lladdr") {print tolower($(i+1)); exit}}')"
    fi

    case "$_mac" in
        [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f])
            printf '%s\n' "$_mac"
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# Report interfaces without assuming OpenWrt names such as br-lan or wan.
fh_list_interfaces() {
    if fh_have ip; then
        ip link show 2>/dev/null
    elif fh_have ifconfig; then
        ifconfig -a 2>/dev/null
    else
        return 1
    fi
}

# Report routes without assuming a particular LAN or WAN interface.
fh_list_routes() {
    if fh_have ip; then
        ip route show 2>/dev/null
    elif fh_have route; then
        route -n 2>/dev/null
    elif [ -r /proc/net/route ]; then
        cat /proc/net/route
    else
        return 1
    fi
}

# Persistence is deliberately not selected automatically. A caller must set
# OPENWIFI_DATA_DIR only after verifying the mount, free space and write access.
fh_data_dir_configured() {
    [ -n "$FH_DATA_DIR" ] && [ -d "$FH_DATA_DIR" ] && [ -w "$FH_DATA_DIR" ]
}

fh_print_capabilities() {
    printf 'platform=%s\n' "$FH_PLATFORM_ID"
    printf 'kernel=%s\n' "$(fh_kernel_release)"
    printf 'architecture=%s\n' "$(fh_architecture)"
    printf 'platform_match=%s\n' no
    fh_platform_match && printf 'platform_match=%s\n' yes
    for _applet in httpd inetd iptables ebtables tc awk sed grep; do
        if fh_busybox_has "$_applet"; then
            printf 'busybox_%s=%s\n' "$_applet" yes
        else
            printf 'busybox_%s=%s\n' "$_applet" no
        fi
    done
    if fh_have iptables; then printf 'iptables=present\n'; else printf 'iptables=missing\n'; fi
    if fh_have ebtables; then printf 'ebtables=present\n'; else printf 'ebtables=missing\n'; fi
    if fh_have tc; then printf 'tc=present\n'; else printf 'tc=missing\n'; fi
    if fh_data_dir_configured; then
        printf 'data_dir=verified-configured\n'
    else
        printf 'data_dir=not-configured\n'
    fi
}

# No automatic execution: source this file and call a helper explicitly.
