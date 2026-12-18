# HG6245D porting notes

## Reuse from common/

| Existing component | Porting decision |
|---|---|
| Portal HTML/CSS/JS | Reuse unchanged initially. |
| Admin HTML/JS | Reuse unchanged initially; test API behavior on target. |
| Session and voucher file model | Preserve; move persistent data to a verified writable mount. |
| Coinbox HTTP endpoints and shared-secret header | Preserve request/response contract; hosting and binding are target-specific. |
| `agent.sh` | Adapt lifecycle and replace OpenWrt-only dependencies before running on FiberHome. |
| `store.sh` | Audit JSON parsing and persistence dependencies; do not assume native `jsonfilter`. |
| `firewall.sh` | Replace nftables/firewall4 logic with a target-specific adapter. |
| `shaping.sh` | Do not enable until kernel and hardware forwarding behavior are measured. |
| `vlan.sh` | Do not port its DSA/UCI logic. FiberHome VLANs are vendor-managed. |
| `openwifi-agent` | Replace the `/etc/rc.common`/procd service with a native init-compatible launcher. |
| `50-openwifi-bootstrap` | Do not run: it changes UCI, DHCP, Wi-Fi, firewall and LAN settings intended for OpenWrt. |

## Known incompatible assumptions in the current router edition

- OpenWrt 24.10, ImageBuilder, UCI, `procd`, `firewall4`, nftables and DSA bridge naming.
- Interface names `br-lan`, `lan1` etc. are not established on this target.
- Existing captive-portal nftables rules must not be applied to the Broadcom system.
- Existing bootstrap sets `10.0.0.1/24`, rewrites DHCP settings and reconfigures wireless. Those actions are unsafe to transplant.
- Existing tc shaping expects `br-lan`, IFB and HTB classes. The presence of a `tc` binary only confirms userspace command support, not kernel support or packet-path compatibility.

## Runtime architecture target

The first implementation should keep the application plane separate from FiberHome's network-control plane:

1. **Presentation:** shared portal and admin static assets.
2. **Local API:** small CGI-compatible or equivalent HTTP endpoints implementing the existing portal/admin/coinbox contract.
3. **State:** file-backed sessions, vouchers and sales logs on verified persistent storage.
4. **Agent:** one low-memory supervised process for session expiry, heartbeat and WAN checks.
5. **Network adapter:** narrowly scoped, idempotent firewall operations using dedicated chains only.
6. **Shaping adapter:** optional capability-gated module, off by default.

A small memory footprint is important: the device reports approximately 208 MiB RAM, with a prior dashboard sample showing around 142 MB in use. The daemon must remain lightweight and avoid a Node.js runtime or database server.

## Required facts before enabling the network adapter

- Actual LAN bridge and the client-facing bridge/VLAN interfaces.
- Whether clients are bridged or routed through the router CPU.
- Actual WAN egress interface(s).
- Current vendor firewall table/chain topology.
- Whether hardware acceleration bypasses CPU iptables accounting for the relevant traffic.
- Native HTTP daemon, document-root configuration and CGI support.
- A supported way to deploy and roll back application files.

Until those are measured, the network adapter must remain non-operative.

## Coinbox adapter progress

A FiberHome-specific CGI handler now lives at
`routers/fiberhome-hg6245d/rootfs/www/coinbox/cgi-bin/coinbox`.
It preserves the ESP8266 routes (`/api/coin-slot/state`,
`/api/coin-payment`, `/api/heartbeat`, and `/api/ota`) and the
`X-Coinbox-Key` header. It uses a small scalar reader for the limited
JSON fields used by these endpoints instead of calling `jsonfilter`. The
handler now fails closed with HTTP 503 if `coinbox_secret` is missing or
empty, and rejects requests with a mismatched `X-Coinbox-Key` using HTTP 403.

The shared `store.sh` now supports optional path overrides while retaining
the existing defaults for all current targets:

- `OPENWIFI_DIR` (default `/etc/openwifi`)
- `OPENWIFI_DATA_DIR` (default `$OPENWIFI_DIR/data`)
- `OPENWIFI_RUN_DIR` (default `/var/run/openwifi`)
- `OPENWIFI_CONFIG_FILE` (default `$OPENWIFI_DIR/config.json`)

The CGI adapter can locate the library through `OPENWIFI_LIB_DIR` or the
more specific `OPENWIFI_STORE_LIB`. These values must be supplied by the
eventual CGI/service launch configuration; they are not automatically
persisted by this source change.

A host-side smoke test has been added:
`sh test/fiberhome-coinbox-smoke.sh` (run from the repository root).
It exercises state, payment persistence through the actual shared
`store.sh`, missing/wrong secret rejection, heartbeat recording, and
malformed payment input using temporary directories.

This is still source code only. The smoke test does not emulate the HG6245D
HTTP server, filesystem permissions, BusyBox/ash behavior, or router
networking. Before deployment, the package must install the handler with
executable permissions, configure the web server to route the four API
paths to it, and confirm that the selected library, configuration, data,
and runtime paths exist and are writable. Nothing has been deployed to
the router.


## Brazilian RP2725 reference comparison

A second HG6245D/RP2725 container was inspected and compared with KiTifi v0.57. Both images share an identical `filestruct_full.bin` and embedded FDT, but their rootfs and app payloads differ. The Brazilian app includes printable profile markers for both `PH_PLDT` and `PH_CONVERGE`; the KiTifi v0.57 app scan contains `PH_PLDT` but not `PH_CONVERGE`, and contains KiTifi-specific package markers. The Brazilian header does not contain the `KTFSIG1` marker seen in v0.57; this is not a signature-verification result.

See [firmware-reference/BRAZIL-vs-KITIFI-v0.57.md](firmware-reference/BRAZIL-vs-KITIFI-v0.57.md). Use [tools/inspect_rp2725_container.py](tools/inspect_rp2725_container.py) for read-only extraction and comparison metadata. Neither image has been proven interchangeable, and no flashable image is produced.
