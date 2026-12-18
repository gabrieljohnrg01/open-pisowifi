#!/usr/bin/env python3
"""Read-only inspector/carver for FiberHome RP2725 firmware containers.

This utility only validates and extracts existing sections. It does not patch,
repack, sign, or create firmware suitable for flashing.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import struct
from pathlib import Path

HEADER_SIZE = 0xE00
UBIFS_MAGIC = bytes.fromhex("31181006")
FDT_MAGIC = bytes.fromhex("d00dfeed")
SECTION_TABLE = (
    (0x200, 0x220, "rootfs.ubifs"),
    (0x230, 0x250, "filestruct_full.bin"),
    (0x260, 0x280, "app.ubifs"),
)
HEADER_STRINGS = (0x00, 0x10, 0x20, 0x30, 0x44, 0x50, 0x110, 0x134, 0x140)
PROFILE_RE = re.compile(
    r"^(?:DEVICE_CLASS=[A-Z0-9_ ]+|ISP_(?:NAME|MINOR_NAME|USER)=[A-Z0-9_]+)$"
)
KITIFI_RE = re.compile(r"^kitifi(?:[-_.][A-Za-z0-9_.-]+)?$", re.IGNORECASE)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def c_string(buf: bytes, offset: int) -> str:
    end = buf.find(b"\0", offset)
    if end < 0:
        end = len(buf)
    return buf[offset:end].decode("ascii", errors="replace")


def printable_strings(buf: bytes, min_len: int = 4) -> list[str]:
    pattern = rb"[\x20-\x7e]{" + str(min_len).encode("ascii") + rb",}"
    return [m.group().decode("ascii", errors="replace") for m in re.finditer(pattern, buf)]


def inspect(source: Path, out_dir: Path) -> dict:
    raw = source.read_bytes()
    if len(raw) < HEADER_SIZE:
        raise ValueError("Input is smaller than the expected RP2725 container header")

    platform_string = c_string(raw, 0x50)
    product_string = c_string(raw, 0x140)
    if platform_string != "SIPRP2725" or product_string != "RP2725":
        raise ValueError(
            "RP2725 identifiers were not found at expected header offsets "
            f"(platform={platform_string!r}, product={product_string!r})"
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    section_dir = out_dir / "sections"
    section_dir.mkdir(exist_ok=True)

    sections = []
    cursor = HEADER_SIZE
    for name_offset, size_offset, expected_name in SECTION_TABLE:
        name = c_string(raw, name_offset)
        if name != expected_name:
            raise ValueError(
                f"Unexpected section name at 0x{name_offset:X}: {name!r}; "
                f"expected {expected_name!r}"
            )
        size_text = c_string(raw, size_offset)
        if not size_text.isdecimal():
            raise ValueError(f"Invalid size field for {name}: {size_text!r}")
        size = int(size_text, 10)
        end = cursor + size
        if end > len(raw):
            raise ValueError(f"Section {name} runs beyond the end of the input")
        payload = raw[cursor:end]
        dest = section_dir / name
        dest.write_bytes(payload)
        sections.append({
            "name": name,
            "offset": cursor,
            "offset_hex": hex(cursor),
            "size": size,
            "size_hex": hex(size),
            "end_offset": end,
            "end_offset_hex": hex(end),
            "sha256": sha256(payload),
            "leading_bytes_hex": payload[:16].hex(" "),
            "ubifs_magic_valid": payload.startswith(UBIFS_MAGIC) if name.endswith(".ubifs") else None,
            "output": str(dest),
        })
        cursor = end

    if cursor != len(raw):
        raise ValueError(
            f"Declared sections end at 0x{cursor:X}, but file ends at 0x{len(raw):X}"
        )

    filestruct = (section_dir / "filestruct_full.bin").read_bytes()
    fdt_offset = filestruct.find(FDT_MAGIC)
    fdt_info = None
    if fdt_offset >= 0:
        if fdt_offset + 40 > len(filestruct):
            raise ValueError("FDT marker found but header is truncated")
        fdt_size = struct.unpack_from(">I", filestruct, fdt_offset + 4)[0]
        fdt_end = fdt_offset + fdt_size
        if fdt_size < 40 or fdt_end > len(filestruct):
            raise ValueError("FDT declared size is outside filestruct_full.bin")
        dtb_path = section_dir / "96846.dtb"
        dtb = filestruct[fdt_offset:fdt_end]
        dtb_path.write_bytes(dtb)
        fdt_info = {
            "offset_in_filestruct": fdt_offset,
            "offset_hex": hex(fdt_offset),
            "size": fdt_size,
            "sha256": sha256(dtb),
            "contains_bcm96846": b"brcm,bcm96846" in dtb,
            "contains_cortex_a7": b"arm,cortex-a7" in dtb,
            "contains_cferam_name": b"cferam.000" in filestruct,
            "output": str(dtb_path),
        }

    app_data = (section_dir / "app.ubifs").read_bytes()
    rootfs_data = (section_dir / "rootfs.ubifs").read_bytes()
    app_strings = printable_strings(app_data)
    rootfs_strings = printable_strings(rootfs_data)
    profiles = sorted({s for s in app_strings if PROFILE_RE.match(s)})
    kitifi_markers = sorted({s for s in (app_strings + rootfs_strings) if KITIFI_RE.match(s)})
    raw_markers = {
        "PH_CONVERGE": b"PH_CONVERGE" in app_data,
        "PH_PLDT": b"PH_PLDT" in app_data,
        "BRAZIL": b"BRAZIL" in app_data,
        "S99kitifi": b"S99kitifi" in rootfs_data,
    }

    marker_offset = raw.find(b"KTFSIG1\0", 0, 0x200)
    header_strings = {
        hex(offset): c_string(raw, offset)
        for offset in HEADER_STRINGS
        if c_string(raw, offset)
    }
    report = {
        "input": str(source),
        "file_size": len(raw),
        "sha256": sha256(raw),
        "header_size": HEADER_SIZE,
        "platform": platform_string,
        "product": product_string,
        "header_strings": header_strings,
        "ktfsig1_marker": {
            "present": marker_offset >= 0,
            "offset": marker_offset if marker_offset >= 0 else None,
            "note": "Marker presence/absence is reported only; this utility does not verify signatures.",
        },
        "sections": sections,
        "embedded_fdt": fdt_info,
        "app_profile_strings": profiles,
        "kitifi_named_markers": kitifi_markers,
        "selected_raw_markers": raw_markers,
        "sections_end_offset": cursor,
        "container_lengths_valid": cursor == len(raw),
        "warning": (
            "Offline extraction only. UBIFS filesystems are not expanded or mount-tested. "
            "Extracted sections are not standalone upgrade images and must not be flashed."
        ),
    }
    (out_dir / "report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")

    lines = [
        "RP2725 firmware container inspection",
        "====================================",
        f"Input: {source.name}",
        f"Size: {len(raw):,} bytes",
        f"SHA-256: {report['sha256']}",
        f"Platform/product: {platform_string} / {product_string}",
        f"KTFSIG1 marker: {'present at ' + hex(marker_offset) if marker_offset >= 0 else 'not present'} (not a signature verdict)",
        "",
        "Sections:",
    ]
    for section in sections:
        lines.append(
            f"- {section['name']}: {section['size']:,} bytes at {section['offset_hex']}; "
            f"SHA-256 {section['sha256']}"
        )
    if fdt_info:
        lines.extend([
            "",
            "Embedded FDT:",
            f"- Offset in filestruct: {fdt_info['offset_hex']}",
            f"- Size: {fdt_info['size']:,} bytes",
            f"- BCM96846: {fdt_info['contains_bcm96846']}",
            f"- Cortex-A7: {fdt_info['contains_cortex_a7']}",
        ])
    lines.extend(["", "Application profile strings:", *[f"- {x}" for x in profiles]])
    lines.extend(["", report["warning"]])
    (out_dir / "report.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("firmware", type=Path)
    parser.add_argument("--out", type=Path, default=Path("rp2725-analysis"))
    args = parser.parse_args()
    report = inspect(args.firmware, args.out)
    print(json.dumps({
        "output": str(args.out.resolve()),
        "sha256": report["sha256"],
        "ktfsig1_marker_present": report["ktfsig1_marker"]["present"],
        "sections": [
            {"name": s["name"], "size": s["size"], "sha256": s["sha256"]}
            for s in report["sections"]
        ],
        "embedded_fdt": report["embedded_fdt"],
        "app_profiles": report["app_profile_strings"],
        "kitifi_named_markers": report["kitifi_named_markers"],
    }, indent=2))


if __name__ == "__main__":
    main()
