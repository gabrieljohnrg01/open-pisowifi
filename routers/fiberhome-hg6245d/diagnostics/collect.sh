#!/bin/sh
# Read-only inventory for an authorized shell session on FiberHome HG6245D.
# Does not change interfaces, firewall rules, services, files or configuration.

section() {
    printf '\n===== %s =====\n' "$1"
}

run_command() {
    _name="$1"
    shift
    if command -v "$_name" >/dev/null 2>&1; then
        printf '\n--- %s ---\n' "$_name"
        "$@" 2>&1
    else
        printf '\n--- %s: not found ---\n' "$_name"
    fi
}

section "PLATFORM"
uname -a 2>&1
[ -r /proc/cpuinfo ] && {
    grep -E '^(processor|model name|Processor|Hardware|Revision):' /proc/cpuinfo 2>/dev/null
}
[ -r /proc/meminfo ] && grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached):' /proc/meminfo 2>/dev/null

section "FILESYSTEMS AND STORAGE"
run_command df df -k
run_command mount mount

section "NETWORK INTERFACES"
run_command ip ip -brief link
run_command ip ip addr show
run_command ifconfig ifconfig -a
run_command brctl brctl show

section "ROUTES AND NEIGHBORS"
run_command ip ip route show
run_command route route -n
[ -r /proc/net/route ] && cat /proc/net/route
[ -r /proc/net/arp ] && cat /proc/net/arp

section "FIREWALL READ-ONLY SNAPSHOT"
run_command iptables iptables -S
run_command iptables iptables -t nat -S
run_command ebtables ebtables -L

section "KERNEL MODULES"
[ -r /proc/modules ] && cat /proc/modules

section "LISTENING SOCKETS"
run_command netstat netstat -lnt
[ -r /proc/net/tcp ] && {
    printf '\n--- /proc/net/tcp ---\n'
    cat /proc/net/tcp
}
[ -r /proc/net/tcp6 ] && {
    printf '\n--- /proc/net/tcp6 ---\n'
    cat /proc/net/tcp6
}

section "BUSYBOX APPLETS (FILTERED)"
if command -v busybox >/dev/null 2>&1; then
    busybox --list 2>/dev/null | grep -E '^(httpd|inetd|nc|nc.openbsd|wget|ip|ifconfig|brctl|iptables|tc|ash|sh|awk|sed|logger)$'
else
    echo "busybox command not found"
fi

section "DONE"
echo "This report is read-only. Review and redact public IPs/MAC addresses before sharing."
