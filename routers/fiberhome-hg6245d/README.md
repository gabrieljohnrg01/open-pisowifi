# FiberHome HG6245D / RP2725 port

The boot-tested voucher prototype lives in `custom_system` and the shared OpenPisoWiFi application is assembled into `custom_system/full` by `assemble-full.py`. Both start through the firmware's existing application startup hook. The prototype listens on 127.0.0.1:8788. The shared application listens on 127.0.0.1:8790.

## Shared application testing

From the router maintenance shell:

```sh
/fhrom/custom/full/start.sh status
/fhrom/custom/full/start.sh credentials
```

The shared application's local username is `admin`. Keep its generated password private. To test on the isolated management LAN, restart the shared service with `OPENWIFI_BIND=192.168.1.1` and visit port 8790. It uses the original portal, admin UI, CGI store and signed-license implementation from `common/rootfs`. The port's native listener supplies the real connected IPv4 peer, and the local JSON query helper implements the expression subset used by the shared CGIs.

The stock boot script mounts its writable data volume at `/fhconf`. The shared service selects `/fhconf/openpisowifi` if that volume is mounted read/write and has space for a new app directory. Otherwise it uses `/var/run/openwifi-rp2725-full-data`. `OPENWIFI_FULL_DATA` can override the directory at startup. The prototype keeps its separate runtime state.

## Build inputs

Run `python assemble-full.py` to refresh the shared application from the common source tree. The legacy RP2725 batch packaging workflow consumes the `custom_system` directory. The full service adds an ARMv7 listener, the JSON helper and a TLS CA bundle copied from Git's installed CA trust package. The listener source lives in `compat/listener.rs`.

To rebuild the listener on the Windows Rust host, set `RUSTC_BOOTSTRAP=1`, compile with `rustc --target armv7-unknown-linux-gnueabi --emit=obj -C panic=abort -O compat/listener.rs`, then link with Rust's `rust-lld -flavor gnu -m armelf_linux_eabi -static -e _start --strip-all -o compat/listener-armv7 listener.o`.

## Network integration

The isolated LAN2 DHCP uplink and single-interface guest policy were confirmed on the physical HG6245D. The selectable manager supports LAN1 for deployment and LAN2 for the lab. The shared session API now uses the same scoped guest firewall rules, with a background expiry worker and byte accounting. Its voucher, pause, resume, and expiry paths passed host-side tests using an isolated mock policy; the combined service still needs target testing. Bandwidth control uses dedicated guest HTB download classes and ingress upload policing when supported by the stock kernel.

For the current lab, start `full/network.sh start lan2 wl0`. The full management dashboard listens on the management bridge address, port 8790. The customer portal listens on `10.0.0.1:8790`. Once validated, `full/network.sh enable lan2 wl0` saves the profile to the app data directory. Deployment defaults select LAN1 as uplink, LAN2 as management, and LAN3, LAN4 and both primary Wi-Fi interfaces as guests. Move the management connection before selecting LAN1. Disconnect the upstream cable during lab reflashes until the selected port is isolated again.

The original licensing engine requires the upstream `usign` verifier, correct router time and verified TLS for cloud operations. `compat/build-usign.sh` builds genuine upstream source using the ARM toolchain. The packaging workspace also has a Windows `build_usign.bat` helper for the downloaded source. The assembler includes the resulting binary when available. VLAN, anti-tether, anti-VPN, coinbox and hardware-specific settings remain subject to target-specific integration. No OpenWrt firmware-flashing CGI is exposed by this port.
