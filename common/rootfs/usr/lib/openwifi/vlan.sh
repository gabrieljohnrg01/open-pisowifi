#!/bin/sh
# OpenPisoWiFi multi-VLAN sub-vendo helper (DSA bridges)
# Creates an isolated 10.<vlan_id>.0.1/24 bridge + DHCP pool + firewall zone membership
# so managed switches or external APs can host sub-vendos on tagged VLANs.

vlan_add() {
    _vid="$1"
    _ports="${2:-lan1 lan2 lan3}" # DSA LAN ports carrying tagged traffic

    case "$_vid" in
        ''|*[!0-9]*) echo "Invalid VLAN ID"; return 1 ;;
    esac
    [ "$_vid" -ge 2 ] && [ "$_vid" -le 250 ] || { echo "VLAN ID must be 2..250"; return 1; }

    _ifname="vlan${_vid}"
    _br="br-vlan${_vid}"

    uci -q delete "network.dev_${_ifname}" || true
    uci set "network.dev_${_ifname}=device"
    uci set "network.dev_${_ifname}.name=${_br}"
    uci set "network.dev_${_ifname}.type=bridge"
    for _p in $_ports; do
        uci add_list "network.dev_${_ifname}.ports=${_p}.${_vid}"
    done

    uci set "network.${_ifname}=interface"
    uci set "network.${_ifname}.device=${_br}"
    uci set "network.${_ifname}.proto=static"
    uci set "network.${_ifname}.ipaddr=10.${_vid}.0.1"
    uci set "network.${_ifname}.netmask=255.255.255.0"
    uci commit network

    uci set "dhcp.${_ifname}=dhcp"
    uci set "dhcp.${_ifname}.interface=${_ifname}"
    uci set "dhcp.${_ifname}.start=10"
    uci set "dhcp.${_ifname}.limit=240"
    uci set "dhcp.${_ifname}.leasetime=2h"
    uci set "dhcp.${_ifname}.force=1"
    uci set "dhcp.${_ifname}.dhcpv6=disabled"
    uci set "dhcp.${_ifname}.ra=disabled"
    uci commit dhcp

    # Add to LAN firewall zone so DNS/HTTP/DHCP work seamlessly
    uci add_list "firewall.@zone[0].network=${_ifname}" 2>/dev/null || true
    uci commit firewall

    /etc/init.d/network reload
    /etc/init.d/dnsmasq reload
    /etc/init.d/firewall reload
}

vlan_remove() {
    _vid="$1"
    _ifname="vlan${_vid}"
    uci -q delete "network.dev_${_ifname}" || true
    uci -q delete "network.${_ifname}" || true
    uci commit network
    uci -q delete "dhcp.${_ifname}" || true
    uci commit dhcp
    uci del_list "firewall.@zone[0].network=${_ifname}" 2>/dev/null || true
    uci commit firewall
    /etc/init.d/network reload
    /etc/init.d/dnsmasq reload
    /etc/init.d/firewall reload
}
