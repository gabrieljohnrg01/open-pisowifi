#!/bin/sh
# FiberHome HG6245D / RP2725 native-platform helpers.
# This library is read-only with respect to router networking and vendor config.

FH_PLATFORM_ID="fiberhome-hg6245d-brazil"
FH_DEFAULT_HOME="/fhconf/data/openwifi" # Candidate path; verify on the live router.
FH_HOME="${OPENWIFI_HOME:-$FH_DEFAULT_HOME}"
FH_RUN_DIR="${OPENWIFI_RUN_DIR:-/var/run/openwifi}"
FH_CONFIG="${OPENWIFI_CONFIG:-${FH_HOME}/openwifi.conf}"

fh_have() { command -v "$1" >/dev/null 2>&1; }

fh_log() {
    if fh_have logger; then logger -t openwifi-fiberhome "$*" 2>/dev/null
    else echo "openwifi-fiberhome: $*" >&2
    fi
}

fh_architecture() { uname -m 2>/dev/null; }
fh_kernel_release() { uname -r 2>/dev/null; }

fh_platform_hint() {
    _arch="$(fh_architecture)"
    _cpu=""
    if [ -r /proc/cpuinfo ]; then
        _cpu="$(awk -F: '/^(Hardware|model name|Processor)[[:space:]]*:/ {sub(/^[[:space:]]+/,"",$2); print $2; exit}' /proc/cpuinfo)"
    fi
    case "$_arch" in
        armv7*|armv6*|aarch64) _arm=yes ;;
        *) _arm=no ;;
    esac
    case "$_cpu" in
        *BCM96846*|*Cortex-A7*|*ARMv7*) _cpu_hint=yes ;;
        *) _cpu_hint=unknown ;;
    esac
    printf 'platform_id=%s\narchitecture=%s\nkernel=%s\narm_arch=%s\ncpu_hint=%s\n' \
        "$FH_PLATFORM_ID" "$_arch" "$(fh_kernel_release)" "$_arm" "$_cpu_hint"
}

fh_busybox_has() {
    _applet="$1"
    fh_have busybox || return 1
    busybox --list 2>/dev/null | grep -qx "$_applet"
}

fh_storage_status() {
    printf 'candidate_home=%s\n' "$FH_HOMe"
    if [ -d "$FH_HOME" ]; then
        printf 'candidate_home_exists=yes\n'
        [ -w "$FH_HOME" ] && printf 'candidate_home_writable=yes\n' || printf 'candidate_home_writable=no\n'
    else
        printf 'candidate_home_exists=no\ncandidate_home_writable=no\n'
    fi
    if [ -r /proc/mounts ]; then
        awk -v p="$FH_HOME" '$2==p || index(p,$2 "/")==1 {print "covering_mount=" $0; found=1} END {if (!found) print "covering_mount=not-found"}' /proc/mounts
    fi
}

fh_list_interfaces() {
    if fh_have ip; then ip -o link show 2>/dev/null
    elif fh_have ifconfig; then ifconfig -a 2>/dev/null
    else return 1
    fi
}

fh_list_routes() {
    if fh_have ip; then ip route show 2>/dev/null
    elif [ -r /proc/net/route ]; then cat /proc/net/route
    else return 1
    fi
}

fh_capabilities() {
    for _cmd in busybox ip ifconfig route iptables iptables-save ebtables tc boa httpd curl ping awk sed grep; do
        if fh_have "$_cmd"; then printf '%s=present\n' "$_cmd"
        else printf '%s=missing\n' "$_cmd"
        fi
    done
    for _applet in httpd ip awk sed grep ash sh; do
        if fh_busybox_has "$_applet"; then printf 'busybox_%s=yes\n' "$_applet"
        else printf 'busybox_%s=no-or-unavailable\n' "$_applet"
        fi
    done
}
