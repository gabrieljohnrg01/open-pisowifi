# RP2725 reference comparison: Brazilian build vs KiTifi v0.57

**Purpose:** offline reference analysis for the HG6245D port. This does not establish that either image is safe to flash.

## Input identity

| Property | Brazilian reference (`hg_RP2725.bin`) | KiTifi v0.57 |
|---|---:|---:|
| File size | 39,121,687 bytes | 40,391,447 bytes |
| SHA-256 | `5ac7d87efafca23605c2a1aaa1f2875300edb7546f57055e85afeff740e49428` | `f0c8bf7af505b937b5dcd9f19b35a3d1eef0558148be2cc5cf8eec5ab0a739c9` |
| Header platform/product | `SIPRP2725` / `RP2725` | `SIPRP2725` / `RP2725` |
| `KTFSIG1\0` marker in first 0x200 bytes | Not present | Present at `0xA0` |

The Brazilian image contains the same RP2725 container section table as KiTifi v0.57. Its first four compatibility strings are `WKE2.094.278A01`, `WKE2.094.277A01`, `WKE2.094.288A01`, and `WKE2.094.290A01`. KiTifi v0.57 instead begins with `WKE2.094.278A11` and includes `WKE2.094.288A01` as its fourth listed string.

The marker difference is recorded only as a header difference. Absence of `KTFSIG1` does **not** establish that the Brazilian image is unsigned, and presence in KiTifi does **not** establish that its signature is valid. Neither updater acceptance nor signature verification has been tested.

## Section comparison

| Section | Offset in both containers | Brazilian size | KiTifi v0.57 size | Result |
|---|---:|---:|---:|---|
| `rootfs.ubifs` | `0xE00` | 15,998,976 | 15,998,976 | Same size, different SHA-256 |
| `filestruct_full.bin` | `0xF42E00` | 3,056,919 | 3,056,919 | **Byte-for-byte identical** |
| `app.ubifs` | `0x122D317` | 20,062,208 | 21,331,968 | Different size and SHA-256 |

Hashes:

- Brazilian rootfs: `c8b31a7376c5f3a37cf11adeb34febb642b796ded0cd9cc3b199b7faf118a1f9`
- KiTifi rootfs: `e277d2e208b8932703d7fe0ee88bdc8e886021cafa2031b926a3016402ac68f6`
- Shared filestruct: `a55cf38b075d1ca71dcba77353738c78bffeaecd14d94b9f50595d721ef3e93c`
- Brazilian app: `8960b18926672490ccd07ab4cc859732bbdbf42f07bdce2e06c68900503cb7b2`
- KiTifi app: `c2180ee6607a27270b9934b66c5f07b9284060bd1d694d55a32dd26d254627a4`

The embedded FDT is byte-for-byte identical in both images: 2,348 bytes at offset `0x1A` inside `filestruct_full.bin`, SHA-256 `c2c8c37f1cea7c8bdf80d30e7b7e5240eb8f7651e0c81950411fc22d3d30d594`. It identifies Broadcom BCM96846 and ARM Cortex-A7. Its memory node declares 64 MiB; compare this with the live device's actual memory map before relying on this DTB for future image work.

## Raw filesystem string findings

These are printable-string observations from raw UBIFS payloads, not a complete extracted filesystem tree. Compressed or binary-only content may not appear in this scan.

### KiTifi v0.57

- The raw rootfs contains `S99kitifi`.
- The raw app contains KiTifi-named markers: `kitifi-base.tar.xz`, `kitifi-cms`, `kitifi-coinws`, `kitifi-dhcpname`, `kitifi-flash`, `kitifi-led`, `kitifi-ntp`, `kitifi-resetwatch`, `kitifi-rngd`, `kitifi-usbcoin`, `kitifi-antitether`, and `kitifi.ktf`.
- App profile strings include `DEVICE_CLASS=HG6245D` and `BRAZIL`, `BZ_ALGAR`, `INTERNATIONAL`, `PH_PLDT`, and `TH_3BB`.
- `PH_CONVERGE` was not found by the printable-string scan of this app payload.

### Brazilian reference

- Its rootfs has the same declared size as KiTifi but a different hash; `S99kitifi` was not found in the raw rootfs scan.
- Its app contains several device classes, including `DEVICE_CLASS=HG6245D`.
- ISP profile strings include `PH_CONVERGE` and `PH_PLDT`, plus Brazil, Chile, Indonesia, Malaysia, Thailand, Romania and international profiles.
- The KiTifi-named component markers listed above were not found by the printable-string scan of this app payload.

## Engineering conclusion

1. The Brazilian firmware is a useful vendor reference for the HG6245D/RP2725 app and operator configuration, especially because it contains a `PH_CONVERGE` profile absent from the KiTifi v0.57 printable-string scan.
2. Identical `filestruct_full.bin` and FDT payloads show that both builds use exactly the same embedded boot/hardware-description payload. This is strong evidence of a shared platform base, but it does not prove that the complete firmware images are interchangeable.
3. KiTifi adds a distinct startup marker and several KiTifi-specific app markers. These should not be mistaken for native FiberHome facilities or dependencies required by OpenPisoWiFi.
4. The native port should use the FiberHome rootfs/app architecture and the actual running system, not by substituting one firmware's app partition into the other.

## Next required analysis

- Fully extract both `rootfs.ubifs` and `app.ubifs` from both images and create a file-level tree diff.
- Inspect `/etc/inittab`, `/etc/rc3.d/*`, service launch scripts, web-server binary/configuration, CGI mapping, mount points and persistent writable directories.
- Determine whether the stock web server can serve OpenPisoWiFi's local API without replacing the management portal.
- Keep network-control changes disabled until the actual bridge, WAN path, firewall and hardware-acceleration behavior are confirmed on the live router.
- Establish the supported update procedure, partition map, integrity checks and recovery path before any deployment experiment.

**Do not flash extracted sections, combine partitions, or use this report as an update procedure.** The carved UBIFS payloads are analysis artifacts, not standalone upgrade files.