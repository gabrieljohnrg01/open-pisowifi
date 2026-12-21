#!/bin/sh
# Read-only capability report for the RP2725 port. No credentials/config dumps.
for cmd in iptables ip6tables ebtables tc dnsmasq httpd jsonfilter usign openssl curl wget flock; do
    command -v "$cmd" || printf '%s unavailable\n' "$cmd"
done
printf '\nIPv4 interfaces and routes\n'
ip -4 addr show
ip -4 route show
printf '\nBridge memberships\n'
brctl show
printf '\nIPv4 forwarding\n'
cat /proc/sys/net/ipv4/ip_forward
printf '\nIPv6 forwarding\n'
cat /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null || true
printf '\nForwarding rules\n'
iptables -t filter -S FORWARD
printf '\nNAT hooks\n'
iptables -t nat -S PREROUTING
iptables -t nat -S POSTROUTING
printf '\nWritable storage candidates\n'
awk '$2=="/fhconf" || $2=="/fhdata" || $2=="/fhrom" || $2=="/var" || $2 ~ /^\/mnt\/usb\// {print $1,$2,$3,$4}' /proc/mounts
df -k /fhconf /fhdata /fhrom /var 2>/dev/null || true
printf '\nTraffic control\n'
tc qdisc show 2>/dev/null || true
