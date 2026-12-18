#!/bin/sh
# Read-only inventory for the live Brazilian FiberHome HG6245D.
# Writes only a report under /tmp. Does not alter vendor config or networking.

OUT="${1:-/tmp/openwifi-fiberhome-audit}"
mkdir -p "$OUT" || exit 1

run_capture() {
    _file="$1"; shift
    { "$@" 2>&1 || true; } > "$OUT/$_file"
}

{
    echo '== PLATFORM =='
    uname -a 2>/dev/null
    echo '-- cpuinfo --'
    grep -E '^(Processor|model name|Hardware|Revision)[[:space:]]*:' /proc/cpuinfo 2>/dev/null || true
    echo '-- device tree compatible --'
    if [ -r /proc/device-tree/compatible ]; then tr '\000' '\n' < /proc/device-tree/compatible; else echo unavailable; fi
    echo '-- memory --'
    grep -E '^(MemTotal|MemFree|Buffers|Cached):' /proc/meminfo 2>/dev/null || true
} > "$OUT/platform.txt"

run_capture mounts.txt cat /proc/mounts
run_capture storage.txt sh -c 'df -k 2>/dev/null; echo; for p in /fhconf /fhconf/data /osgi /var /tmp; do [ -e "$p" ] && ls -ld "$p"; [ -d "$p" ] && [ -w "$p" ] && echo "writable=$p" || true; done'
run_capture partitions.txt cat /proc/mtd
run_capture interfaces.txt sh -c 'ip -o link show 2>/dev/null || ifconfig -a 2>/dev/null; echo; ip -o addr show 2>/dev/null || true'
run_capture routes.txt sh -c 'ip route show 2>/dev/null || cat /proc/net/route 2>/dev/null'
run_capture processes.txt ps w
run_capture init-tree.txt sh -c 'echo "-- inittab --"; cat /etc/inittab 2>/dev/null; echo "-- init.d --"; ls -la /etc/init.d 2>/dev/null; echo "-- rc3.d --"; ls -la /etc/rc3.d 2>/dev/null'
run_capture tools.txt sh -c 'for c in busybox ip ifconfig route iptables iptables-save ebtables tc boa httpd curl ping awk sed grep; do command -v "$c" 2>/dev/null || echo "$c: missing"; done; echo "-- BusyBox applets --"; busybox --list 2>/dev/null'
run_capture firewall.txt sh -c 'iptables -S 2>/dev/null; echo "-- ebtables --"; ebtables -L 2>/dev/null; echo "-- tc qdiscs --"; tc -s qdisc show 2>/dev/null'
run_capture web-config-files.txt sh -c 'for d in /etc /var /www /home /fhconf; do [ -d "$d" ] && find "$d" -type f \( -name "boa.conf" -o -name "httpd.conf" -o -name "web.conf" -o -name "*.conf" \) 2>/dev/null; done | sort -u | head -300'
run_capture web-processes.txt sh -c 'ps w 2>/dev/null | grep -Ei "boa|httpd|webs|lighttpd|nginx|uhttpd|mini_http" | grep -v grep || true'

cat > "$OUT/README.txt" <<'TXT'
Read-only FiberHome audit. Review before making any installation changes.
This report should not contain passwords; nevertheless inspect before sharing.
It intentionally does not dump full configuration files, MTD contents or NVRAM.
TXT
printf 'Audit saved to %s\n' "$OUT"
