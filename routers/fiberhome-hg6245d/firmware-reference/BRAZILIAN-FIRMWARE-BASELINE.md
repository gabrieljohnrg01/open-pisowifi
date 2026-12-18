# Brazilian HG6245D / RP2725 firmware baseline

## Image identity

- Input: `hg_RP2725.bin`
- Length: 39,121,687 bytes
- SHA-256: `5ac7d87efafca23605c2a1aaa1f2875300edb7546f57055e85afeff740e49428`
- Header platform/product strings: `SIPRP2725` / `RP2725`
- `DEVICE_CLASS=HG6245D` appears in the application payload.

## Container layout

The 3,584-byte header is followed by three sections:

| Section | Offset | Length |
|---|---:|---:|
| `rootfs.ubifs` | `0xE00` | 15,998,976 bytes |
| `filestruct_full.bin` | `0xF42E00` | 3,056,919 bytes |
| `app.ubifs` | `0x122D317` | 20,062,208 bytes |

Both UBIFS sections begin with node magic `31 18 10 06`. They have been carved for offline inspection; the filesystems have not yet been expanded into directory trees in this workstream.

## Hardware markers

The FDT begins at offset `0x1A` inside `filestruct_full.bin`, and is 2,348 bytes. It contains:

- `brcm,bcm96846`
- `arm,cortex-a7`
- `96846.dtb`
- `cferam.000`

Do not reuse or replace boot/device-tree resources without verifying the live board and memory map.

## Native operating-system markers

The raw rootfs string scan includes:

- `/etc/inittab`
- `/etc/init.d/mount-fs.sh`
- `/etc/init.d/system-config.sh`
- `/etc/init.d/save-dmesg.sh`
- `/etc/rc3.d`
- `S25mount-fs`, `S35system-config`, `S63save-dmesg`
- `iptables`, `iptables-save`, `iptables-restore`, `ebtables`, `tc`
- `udhcpd`
- GPON-related modules/libraries, including `gponstack.ko`, `bcmgpon.ko`, `libgponif.so`, and `libgponctl.so`
- A `Boa/NM` text marker

The Boa marker is not sufficient to identify the active HTTP daemon or prove CGI support. The actual filesystem tree must be extracted and examined.

## Application/web markers

The app string scan includes legacy web UI route names such as `portal_config.asp` and a web directory marker. It also contains multiple regional operator profile strings. A profile string alone does not establish that the profile is selected for HG6245D; confirm the device-class association in the extracted application files.

## Engineering decisions

- Treat the Brazilian vendor firmware as the sole firmware base for this project.
- Keep vendor boot, GPON/OMCI, network initialization and management UI intact.
- Add OpenPisoWiFi as a separate application plane.
- Use an independently controlled persistent application home after the live mount has been verified.
- Keep firewall and traffic shaping disabled until actual interfaces, chains, kernel support and hardware acceleration are measured.
- Do not repack, patch, sign or flash a replacement firmware image until an approved overlay/update path and recovery method are established.
