# FiberHome platform adapter

`fiberhome.sh` contains read-only helpers for the HG6245D platform.

It deliberately does **not**:

- create or modify firewall chains;
- change LAN/WAN interfaces or routes;
- alter GPON, VLAN, bridge, DHCP or wireless configuration;
- start or stop vendor services;
- choose a persistent data directory automatically.

The target has vendor-managed Broadcom networking. Interface names and forwarding paths must come from live diagnostics, not assumptions copied from the OpenWrt/Ruijie edition.

## Use in a future authorized runtime

The script can be sourced by another POSIX shell script:

```sh
. /path/to/fiberhome.sh
fh_print_capabilities
```

To enable persistent application data in a future build, a deployment configuration must explicitly set `OPENWIFI_DATA_DIR` to a mount that has been verified on the running router. The adapter only checks an already-existing directory; it does not create it or write to it.

## Current status

This is a platform-detection layer, not a complete runtime and not a flashable package. Native HTTP hosting, CGI support, install method, persistent storage, live network topology and kernel shaping support remain separate validation gates.
