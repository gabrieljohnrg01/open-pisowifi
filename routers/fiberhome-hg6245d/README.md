# OpenPisoWiFi — FiberHome HG6245D / RP2725 (Brazilian firmware)

**Selected base: the Brazilian HG6245D firmware uploaded for this project.** This target uses the native FiberHome software stack, not OpenWrt ImageBuilder, UCI, procd, or the Ruijie router image.

## Goal

Run OpenPisoWiFi as an additive application layer on the existing Brazilian FiberHome system. Preserve vendor GPON/OMCI, Ethernet, switch, VLAN, Wi-Fi, DHCP and management services. Do not replace the bootloader, kernel, vendor root filesystem or application partition as a first approach.

## Brazilian firmware identity

- Source image: `hg_RP2725.bin`
- Size: 39,121,687 bytes
- SHA-256: `5ac7d87efafca23605c2a1aaa1f2875300edb7546f57055e85afeff740e49428`
- Platform identifiers: `SIPRP2725` / `RP2725`
- Device class: `HG6245D` is present in the app configuration.
- Hardware description: Broadcom BCM96846 / ARM Cortex-A7.
- Payload sections: `rootfs.ubifs`, `filestruct_full.bin`, `app.ubifs`.

See [Brazilian firmware baseline](firmware-reference/BRAZILIAN-FIRMWARE-BASELINE.md).

The overlay staging script writes a directory/archive under `build/` (or a path supplied as its first argument). It does not produce a vendor firmware image.

## Native application layer in this branch

- `rootfs/usr/lib/openwifi/fiberhome-platform.sh`: platform, storage, interface and capability helpers.
- `rootfs/usr/lib/openwifi/native-store.sh`: POSIX file-backed session, coin-slot and sales storage.
- `rootfs/usr/sbin/openwifi-native-agent`: low-footprint agent for session expiry, WAN status and coinbox heartbeat.
- `rootfs/www/openwifi/cgi-bin/api`: independent shell CGI API for health, coin-slot state, coinbox heartbeat and coin payments; payments fail closed when WAN is offline and require a device secret.
- `test/fiberhome-api-smoke.sh`: host smoke test for the CGI API contract.
- `rootfs/etc/init.d/openwifi-native`: optional init entry point, disabled unless an explicit root-owned config enables it.
- `rootfs/etc/openwifi/fiberhome.conf.example`: safe disabled-by-default configuration template.
- `tools/compatibility-audit.sh`: read-only runtime audit for a future authorized shell session.
- `tools/build-native-overlay.sh`: stages a separate application overlay containing the native agent and shared static portal/admin UI.
- `test/fiberhome-native-smoke.sh` and `test/fiberhome-overlay-build-smoke.sh`: host-side POSIX tests.

The agent does **not** change firewall rules, DHCP, bridges, VLANs, Wi-Fi, routing, GPON or the vendor web server. The init script is not linked into the vendor boot sequence.

## Current blockers

1. Extract the Brazilian `rootfs.ubifs` and `app.ubifs` into file trees to identify native startup files, web server binary/configuration, document root, CGI support and application paths.
2. Verify a persistent writable location and free space on the running router. `/fhconf/data/openwifi` is only a candidate path, not yet confirmed.
3. Verify CGI execution and route mapping for the independent API on the real native web stack; do not replace the vendor management interface.
4. Identify the client-facing bridge/interface, WAN path and existing firewall policy. Only then can a dedicated, reversible firewall adapter be implemented.
5. Establish the supported update/overlay method and recovery procedure before creating any firmware package.

## Build/deployment status

This is native application-layer source code, not a firmware image builder. The native store and API have host-side smoke tests, but are not yet validated against the router's BusyBox/ash or native web server. Run `sh test/fiberhome-api-smoke.sh` from the repository root. No flashable BIN is produced. Do not flash extracted UBIFS sections.
