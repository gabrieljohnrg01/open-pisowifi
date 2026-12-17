# OpenPisoWiFi — FiberHome HG6245D (RP2725)

**Status: platform-port scaffold / not flashable**

This target is intentionally separate from the existing Ruijie RG-EW1200G PRO edition. It reuses the shared OpenPisoWiFi portal, admin UI, session/voucher model and ESP8266 coinbox protocol where their dependencies can be supported.

## Hardware and firmware facts established so far

- Device: FiberHome HG6245D, RP2725 base.
- SoC/userspace architecture: ARMv7 Cortex-A7.
- Native Linux kernel: 4.1.45.
- Reported RAM: approximately 208 MiB.
- Base networking is FiberHome/Broadcom SDK, not a normal OpenWrt installation.
- FiberHome startup creates GPON/VEIP/WAN interfaces and initializes vendor bridge/network components.
- Native rootfs contains `iptables`, `ebtables`, `tc` and BusyBox.
- The extracted native BusyBox is approximately 1.55 MB. A strings scan did not find an `httpd` applet marker; this is suggestive, not conclusive.
- KiTifi carries a separate OpenWrt-derived runtime with `uhttpd`, but this target must not depend on KiTifi's encrypted application payload, license state or boot process.

## Porting rules

1. Do not replace or rewrite FiberHome GPON, OMCI, Ethernet, switch, VLAN or Wi-Fi initialization.
2. Do not overwrite FiberHome's native web-management service or assume its HTTP server supports CGI.
3. Keep OpenPisoWiFi data under a dedicated persistent directory after its writable mount and capacity have been verified. Do not assume `/etc`, `/fhconf` or `/osgi` is suitable until checked on the running device.
4. Use a separate service lifecycle compatible with the native init system; do not depend on OpenWrt `procd` or UCI.
5. Keep firewall rules in dedicated chains and install/remove only those chains. Do not flush vendor firewall tables or change the router's default LAN/WAN topology.
6. Keep bandwidth shaping disabled until the kernel qdisc/classifier support and Broadcom packet-acceleration path are verified on the actual device.
7. Do not produce or flash a firmware image until the full partition layout, image format, integrity/signature requirements and a recovery path are established.

## Current implementation scope

- `platform/`: target-specific capability and platform adapters (to be implemented).
- `diagnostics/collect.sh`: read-only runtime inventory for a future authorized shell session.
- `rootfs/etc/openwifi/platform`: platform identifier.

## Not yet established

- Native web server executable and whether it supports CGI or configurable document roots.
- A supported, authorized way to install/run additional files on the stock system.
- Actual live LAN bridge, client-facing interfaces, routed WAN interface and packet path.
- Whether native iptables/ebtables rules can reliably intercept clients without conflicting with Broadcom acceleration.
- Kernel support for HTB/TBF/IFB and usable ingress mirroring on the live kernel.
- Writable persistent storage and available free space.

## Development and deployment

This directory is **not a firmware builder** and intentionally does not emit a BIN. The first milestone is a separately testable application runtime and platform adapter. Deployment remains blocked until a supported installation route and the live network layout are known.

See [PORTING-NOTES.md](PORTING-NOTES.md) for the mapping from the existing OpenWrt edition.
