# Brazilian HG6245D native porting notes

## Selected base

Use only the Brazilian `hg_RP2725.bin` supplied for this project. The intended architecture is an additive OpenPisoWiFi application layer on top of the vendor firmware. Do not port the OpenWrt bootstrap or assume the router should be converted into OpenWrt.

## Confirmed from the Brazilian image

- The container identifies itself as `SIPRP2725` / `RP2725`.
- `DEVICE_CLASS=HG6245D` occurs in the application configuration strings.
- Embedded hardware strings identify Broadcom BCM96846 and ARM Cortex-A7.
- The container includes `rootfs.ubifs`, `filestruct_full.bin` and `app.ubifs`.
- Raw rootfs strings identify `/etc/inittab`, `/etc/init.d/mount-fs.sh`, `/etc/init.d/system-config.sh`, `/etc/init.d/save-dmesg.sh`, `/etc/rc3.d`, and startup names `S25mount-fs`, `S35system-config`, `S63save-dmesg`.
- Raw rootfs strings include `iptables`, `iptables-save`, `iptables-restore`, `ebtables` and `tc`.
- The rootfs string scan contains a `Boa/NM` marker. This does not prove the executable name/path, active process, CGI support, document root or whether a second listener can be run safely.
- The app contains legacy web UI markers such as `portal_config.asp`. The actual web tree and route behavior still need filesystem extraction.

These are string-level findings, not a complete filesystem inspection. See [Brazilian firmware baseline](firmware-reference/BRAZILIAN-FIRMWARE-BASELINE.md).

## Native OpenPisoWiFi architecture

Keep the vendor control plane intact and add a separate OpenPisoWiFi application plane:

1. Static customer portal and admin assets copied into a dedicated OpenPisoWiFi document root.
2. Native HTTP/CGI integration discovered from the extracted Brazilian web server configuration. Do not replace the vendor web root or management listener.
3. POSIX shell API/coinbox layer using a dedicated shared-secret file and the native file-backed store.
4. A small native agent for session expiry, WAN checking and coinbox heartbeat.
5. A separate firewall adapter using dedicated vendor-compatible chains, disabled until the live client and WAN path are known.
6. Optional rate shaping only after checking kernel qdisc support and Broadcom hardware forwarding behavior.

## Current source files

| File | Current responsibility |
|---|---|
| `rootfs/usr/lib/openwifi/fiberhome-platform.sh` | Read-only platform/capability/storage inspection |
| `rootfs/usr/lib/openwifi/native-store.sh` | POSIX file-backed sessions, slot state and sales |
| `rootfs/usr/sbin/openwifi-native-agent` | Session expiry, WAN state and coinbox heartbeat |
| `rootfs/etc/init.d/openwifi-native` | Opt-in init wrapper; not yet registered in vendor startup |
| `rootfs/etc/openwifi/fiberhome.conf.example` | Disabled-by-default configuration |
| `tools/compatibility-audit.sh` | Read-only live system inventory |
| `tools/build-native-overlay.sh` | Stages app files and shared static UI under a separate candidate app directory |
| `test/fiberhome-native-smoke.sh` | Host-side storage/agent safety smoke test |
| `test/fiberhome-overlay-build-smoke.sh` | Verifies the staging archive and disabled-by-default config |

The agent does not invoke UCI, procd, nftables, iptables, ifup/ifdown, or any network mutation. It currently provides state maintenance only; it does not yet enforce captive portal restrictions or per-client speed limits.

## Confirmed Brazilian web-stack findings (offline extraction, 2026-12-18)

The extracted Brazilian application tree is available under `app/bin` and contains:

- `webs` and `runWeb.sh`; the launcher starts `./webs -L 3 -M 1 -S 100 -m all` from the app/bin working directory.
- `web/` is the vendor static/dynamic ASP document tree, with pages under `application/`, `internet/`, `management/`, `state/`, `wireless/`, and other vendor sections.
- Sample ASP pages invoke server-side functions such as `getCfgGeneral()`, `wirelessBasicSync()`, and `setLanSync()`.
- Vendor forms post to built-in routes such as `/goform/wirelessBasic` and `/goform/setLan`.
- The `webs` executable contains strings for `websFormHandler`, `websAspRequest`, `websAspDefine`, `/goform`, and `/cgi-bin`. This confirms compiled form/ASP/CGI-related machinery, but does not establish a filesystem CGI mapping or prove arbitrary CGI execution is enabled.
- No standalone `.cgi` files or CGI directory were found in the extracted app tree during the current scan.
- Rootfs BusyBox is present. The inspected BusyBox strings expose `awk`, `base64`, `cut`, `grep`, `md5sum`, `mount`, `nc`, `sed`, and `sha256sum`; they did not confirm an `httpd` applet. This string scan is provisional; runtime `busybox --list` output is authoritative.

### Integration consequence

Do not modify `webs`, replace the vendor webroot, or register guessed `/goform` handlers. Keep OpenPisoWiFi's HTTP backend marked unconfigured until the CGI mapping or a safe independent listener is demonstrated. The next implementation task is to identify the server's route/configuration mechanism or validate a separate listener on the live router. The existing overlay remains staging-only; it is not installable firmware.

## Storage

`/fhconf/data/openwifi` is a candidate application home only because `/fhconf/data` appears in the firmware strings. Its mount, persistence across reboot, write permissions and available free space are not yet verified. The native runtime must remain disabled until these are confirmed on the live unit.

## Web integration

Do not assume that the native server is Boa merely because `Boa/NM` appears in strings. After extracting both UBIFS trees, identify:

- Actual web-server executable and process arguments.
- Exact config file and port/listener.
- Document root and existing management routes.
- Whether CGI is compiled/enabled, and the CGI directory mapping.
- Whether a separate listener can be started without binding over the management interface.
- Whether the server executes CGI scripts with the required environment and permissions.

Preferred path is an independent OpenPisoWiFi document root and API route that leaves the vendor management portal untouched.

## Network integration

Before enabling captive portal enforcement, inspect the live:

- LAN/client bridge and any VLAN subinterfaces.
- WAN egress interface and routed/bridged topology.
- Existing `iptables` and `ebtables` chains.
- Broadcom packet acceleration/hardware forwarding path.
- Whether client MACs are visible at the routing/filtering point.

Do not flush vendor firewall tables. Do not modify GPON, OMCI, switch, VLAN, DHCP or Wi-Fi startup. Do not assume a `tc` binary means HTB/IFB works in the kernel.

## Test status and deployment gate

Run the host test from the repository root:

```sh
sh test/fiberhome-native-smoke.sh
```

The test validates local file-backed session/slot/sales behavior and checks that the first agent version remains free of OpenWrt/network-control invocations. It does not emulate BusyBox/ash, the vendor web server or live networking.

Stage the application overlay with `sh routers/fiberhome-hg6245d/tools/build-native-overlay.sh`. Run both host tests from the repository root:

```sh
sh test/fiberhome-native-smoke.sh
sh test/fiberhome-overlay-build-smoke.sh
```

No firmware image has been rebuilt. Do not flash standalone UBIFS sections. Deployment requires the extracted Brazilian file tree, live storage/interface audit, supported overlay/update route and a tested recovery procedure.
