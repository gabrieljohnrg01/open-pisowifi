# Brazilian HG6245D / RP2725 App Web-Stack Analysis

Status: static analysis of the supplied Brazilian filesystem extraction. No live-router behavior has been tested.

## Confirmed firmware layout

The supplied Brazilian app filesystem contains:

- `bin/webs` — the proprietary FiberHome web server.
- `bin/runWeb.sh` — starts `./webs -L 3 -M 1 -S 100 -m all &`.
- `fhshell/initialize.sh` — changes directory to `/fhrom/bin` and then runs `/fhrom/bin/runWeb.sh`.
- `bin/web/` — the existing FiberHome web application, including `login.html`, ASP pages, scripts, styles, and images.

The web server binary contains the following CGI-related strings and handlers:

- `websDefaultHandler`, `websDefaultOpen`
- `/cgi-bin`
- `Execution of cgi process failed`
- `Invalid CGI URL`, `Missing CGI name`
- `CGI process file is not executable`
- `PATH_TRANSLATED`, `SCRIPT_NAME`

It also contains the relative web-directory string `./web` and the default page string `default.asp`. Since the startup script changes to `/fhrom/bin` before launching the server, the effective document-root candidate is `/fhrom/bin/web`.

**Interpretation:** the binary appears to include a standard CGI execution path. Therefore the natural additive integration point is `/fhrom/bin/web/cgi-bin/`, while retaining the vendor web server and all existing FiberHome pages. This is strong static evidence, not a successful runtime CGI test on the HG6245D.

## Existing OpenPisoWiFi UI/API compatibility

The shared OpenPisoWiFi UI currently requests:

- Portal API: `/cgi-bin/api?action=status`, `slot-open`, `slot-close`, `claim`, `pause`, `resume`, and `voucher`.
- Admin API: `/cgi-bin/admin?action=...`.
- Static assets: `/assets/portal.css`, `/assets/portal.js`, and `/assets/admin.js`.

The FiberHome-specific API currently in `routers/fiberhome-hg6245d/rootfs/www/openwifi/cgi-bin/api` instead switches on `PATH_INFO` values such as `/api/health`, `/api/heartbeat`, and `/api/coin-payment`. It does **not** implement the action/query contract expected by the current portal UI.

The shared admin CGI is not directly portable: it sources the generic OpenWrt store, firewall, shaping, watchdog, and VLAN libraries. Those are not the FiberHome-native libraries used by this port.

Before packaging the UI, the FiberHome API adapter must be brought into line with the UI contract, or the UI must be deliberately adapted. Do not simply copy the generic admin CGI and assume it will work.

## Startup integration candidate

`/fhrom/fhshell/initialize.sh` is the firmware's app initialization script. It starts the vendor services, calls `runTr069`, then launches the web server. The app volume is mounted at `/fhrom` read-only by the rootfs mount script.

A minimal boot hook can be added to the app initialization sequence, but it must be disabled by default and use the writable `/fhconf` area only for runtime state/configuration. No GPON, OMCI, VLAN, bridge, DHCP, Wi-Fi, or vendor firewall behavior should be changed in this integration stage.

## UBIFS geometry recovered from original images

The original raw Brazilian UBIFS images have these superblock fields:

| Field | App | Rootfs |
|---|---:|---:|
| Minimum I/O size | 2,048 bytes | 2,048 bytes |
| Logical eraseblock size | 126,976 bytes | 126,976 bytes |
| Current LEB count | 158 | 126 |
| Maximum LEB count | 1,024 | 2,048 |
| Default compressor | zlib | zlib |
| Log LEBs | 5 | 5 |
| LPT LEBs | 2 | 2 |
| Orphan LEBs | 1 | 1 |
| Journal heads | 1 | 1 |
| Fanout | 8 | 8 |
| LPT save count | 256 | 256 |
| UBIFS format version | 4 | 4 |

Current raw sizes equal current LEB count multiplied by LEB size:

- App: 20,062,208 bytes.
- Rootfs: 15,998,976 bytes.

The `-c` option to `mkfs.ubifs` specifies the maximum LEB count, while the generated filesystem's actual LEB count is finalized from the constructed filesystem. Thus these values are a strong rebuild baseline, but the firmware's UBI volume sizing/update behavior still has to be checked before producing a flashable package.

## Extraction caveat

The uploaded `Brazilian-UBIFS-filetrees.zip` is CRC-valid and contains the regular files used for this analysis, but its Windows-side packaging omitted symlinks. For example, `Brazilian-rootfs/etc/rc3.d/` is absent even though `rcS` iterates that directory at boot. The archive therefore must not be treated as a complete, permission- and symlink-faithful source tree for rebuilding either UBIFS image.

## Remaining gates

1. Re-extract the original UBIFS trees in a Linux filesystem so symlinks and Unix modes are preserved.
2. Implement and test a FiberHome-native CGI API matching the current portal UI, including a real coinbox/controller contract.
3. Validate startup, storage, CGI execution, and WAN detection on the actual device.
4. Determine UBI volume sizing, upgrade validation/signature rules, and rollback behavior.
5. Rebuild both UBIFS sections and the outer firmware container, then verify all lengths/checksums before calling any image flashable.

No firmware image was produced by this analysis.
