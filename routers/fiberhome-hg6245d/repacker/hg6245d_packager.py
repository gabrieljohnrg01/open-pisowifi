#!/usr/bin/env python3
import argparse
import hashlib
import os
import struct
import sys
import zlib

OUTER_HDR_SIZE = 0x100
INNER_HDR_SIZE = 0x100
PART_TABLE_OFF = 0x200
PART_TABLE_SIZE = 0xC00  # 3072 bytes (64 x 48B entries)
ENTRY_SIZE = 48          # 32B name + 16B ASCII decimal size
DATA_START = 0xE00       # 3584 bytes
ATOS_MAGIC = b"~@$^*)+ATOS!#%&("

# Max volume capacities from HG6245D ubinfo -a (LEB = 126976 bytes)
VOLUME_LIMITS = {
    "rootfs.ubifs": 160 * 126976,       # 20,316,160 bytes (19.4 MiB)
    "app.ubifs": 240 * 126976,          # 30,474,240 bytes (29.1 MiB)
    "filestruct_full.bin": 31 * 126976, #  3,936,256 bytes ( 3.8 MiB)
}

# Precompute MSB-first (MPEG-2) CRC32 table (poly 0x04C11DB7)
_MSB_TBL = []
for _i in range(256):
    _c = _i << 24
    for _ in range(8):
        _c = ((_c << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if (_c & 0x80000000) else (_c << 1) & 0xFFFFFFFF
    _MSB_TBL.append(_c)


def crc32_inner(buf: bytes) -> int:
    """Reflected IEEE CRC32 with init=0, xorout=0 (inner ATOS @ 0x166)."""
    return (zlib.crc32(buf, 0xFFFFFFFF) ^ 0xFFFFFFFF) & 0xFFFFFFFF


def crc32_outer(buf: bytes) -> int:
    """MSB-first MPEG-2 CRC32 with init=0xFFFFFFFF, xorout=0 (outer @ 0x5A)."""
    c = 0xFFFFFFFF
    tbl = _MSB_TBL
    for b in buf:
        c = ((c << 8) & 0xFFFFFFFF) ^ tbl[((c >> 24) ^ b) & 0xFF]
    return c & 0xFFFFFFFF


def parse_partition_table(data: bytes):
    entries = []
    for off in range(PART_TABLE_OFF, PART_TABLE_OFF + PART_TABLE_SIZE, ENTRY_SIZE):
        raw_name = data[off : off + 32].split(b"\x00", 1)[0]
        raw_size = data[off + 32 : off + 48].split(b"\x00", 1)[0]
        if not raw_name:
            continue
        entries.append((raw_name.decode("ascii"), int(raw_size.decode("ascii"))))
    return entries


def cmd_verify(args):
    with open(args.firmware, "rb") as f:
        data = f.read()

    if len(data) < DATA_START:
        print("FAIL: File too small.", file=sys.stderr)
        sys.exit(1)

    outer = data[:OUTER_HDR_SIZE]
    inner = data[OUTER_HDR_SIZE:PART_TABLE_OFF]
    table = data[PART_TABLE_OFF:DATA_START]
    payload = data[DATA_START:]

    ok = True
    magic_ok = inner[:16] == ATOS_MAGIC
    print(f"ATOS Magic:    {'OK' if magic_ok else 'FAIL'}")
    ok &= magic_ok

    exp_size = struct.unpack_from(">I", outer, 0x5E)[0]
    act_size = len(data) - OUTER_HDR_SIZE
    size_ok = exp_size == act_size
    print(f"Outer Size:    {'OK' if size_ok else 'FAIL'} (hdr={exp_size}, actual={act_size})")
    ok &= size_ok

    exp_inner_crc = struct.unpack_from("<I", inner, 0x66)[0]
    act_inner_crc = crc32_inner(payload)
    inner_ok = exp_inner_crc == act_inner_crc
    print(f"Inner CRC32:   {'OK' if inner_ok else 'FAIL'} (hdr=0x{exp_inner_crc:08X}, calc=0x{act_inner_crc:08X})")
    ok &= inner_ok

    exp_outer_crc = struct.unpack_from("<I", outer, 0x5A)[0]
    act_outer_crc = crc32_outer(inner + table)
    outer_ok = exp_outer_crc == act_outer_crc
    print(f"Outer CRC32:   {'OK' if outer_ok else 'FAIL'} (hdr=0x{exp_outer_crc:08X}, calc=0x{act_outer_crc:08X})")
    ok &= outer_ok

    entries = parse_partition_table(data)
    total_parts = sum(sz for _, sz in entries)
    parts_ok = total_parts == len(payload)
    print(f"Partitions:    {'OK' if parts_ok else 'FAIL'} ({len(entries)} entries, sum={total_parts}B)")
    for name, sz in entries:
        limit = VOLUME_LIMITS.get(name)
        status = f" / max {limit}B" if limit else ""
        if limit and sz > limit:
            status += " [OVERFLOW!]"
            ok = False
        print(f"  - {name:22s} {sz:10d} bytes{status}")
    ok &= parts_ok

    print(f"\nSHA256:        {hashlib.sha256(data).hexdigest()}")
    print(f"Result:        {'VALID FIRMWARE IMAGE' if ok else 'VALIDATION FAILED'}")
    sys.exit(0 if ok else 1)


def cmd_unpack(args):
    with open(args.base, "rb") as f:
        data = f.read()

    os.makedirs(args.out_dir, exist_ok=True)
    entries = parse_partition_table(data)
    cursor = DATA_START

    print(f"Unpacking {args.base} -> {args.out_dir}/")
    for name, size in entries:
        chunk = data[cursor : cursor + size]
        if len(chunk) != size:
            print(f"Error: truncated partition {name}", file=sys.stderr)
            sys.exit(1)
        with open(os.path.join(args.out_dir, name), "wb") as f:
            f.write(chunk)
        print(f"  - {name:22s} offset=0x{cursor:07X} size={size}")
        cursor += size


def cmd_pack(args):
    with open(args.base, "rb") as f:
        base = f.read()

    outer = bytearray(base[:OUTER_HDR_SIZE])
    inner = bytearray(base[OUTER_HDR_SIZE:PART_TABLE_OFF])
    orig_entries = parse_partition_table(base)

    overrides = {}
    if args.rootfs:
        overrides["rootfs.ubifs"] = args.rootfs
    if args.filestruct:
        overrides["filestruct_full.bin"] = args.filestruct
    if args.app:
        overrides["app.ubifs"] = args.app

    table = bytearray(PART_TABLE_SIZE)
    payloads = []
    cursor = DATA_START

    for idx, (name, orig_size) in enumerate(orig_entries):
        if name in overrides:
            with open(overrides[name], "rb") as f:
                blob = f.read()
            src = f"CUSTOM ({overrides[name]})"
        else:
            blob = base[cursor : cursor + orig_size]
            src = "base"
        cursor += orig_size

        limit = VOLUME_LIMITS.get(name)
        if limit and len(blob) > limit:
            print(
                f"ERROR: {name} ({len(blob)}B) exceeds UBI volume limit ({limit}B)!",
                file=sys.stderr,
            )
            sys.exit(1)

        ent_off = idx * ENTRY_SIZE
        name_b = name.encode("ascii")[:31]
        size_b = str(len(blob)).encode("ascii")[:15]
        table[ent_off : ent_off + len(name_b)] = name_b
        table[ent_off + 32 : ent_off + 32 + len(size_b)] = size_b

        payloads.append(blob)
        print(f"  [{idx}] {name:22s} {len(blob):10d} B  ({src})")

    payload_blob = b"".join(payloads)

    # 1. Compute and write Inner ATOS CRC32 (LE uint32 @ 0x166)
    inner_crc = crc32_inner(payload_blob)
    struct.pack_into("<I", inner, 0x66, inner_crc)

    # 2. Compute and write Outer Header CRC32 (LE uint32 @ 0x5A) over inner + table
    outer_crc = crc32_outer(bytes(inner) + bytes(table))
    struct.pack_into("<I", outer, 0x5A, outer_crc)

    # 3. Write Outer Payload Size (BE uint32 @ 0x5E) over 0x100..EOF
    body = bytes(inner) + bytes(table) + payload_blob
    struct.pack_into(">I", outer, 0x5E, len(body))

    out_bytes = bytes(outer) + body
    with open(args.output, "wb") as f:
        f.write(out_bytes)

    print(f"\nPacked:        {args.output} ({len(out_bytes)} bytes)")
    print(f"Inner CRC32:   0x{inner_crc:08X}")
    print(f"Outer CRC32:   0x{outer_crc:08X}")
    print(f"SHA256:        {hashlib.sha256(out_bytes).hexdigest()}")


def main():
    p = argparse.ArgumentParser(description="FiberHome HG6245D (RP2725) .bin Unpacker, Packager & Verifier")
    sub = p.add_subparsers(dest="cmd", required=True)

    p_ver = sub.add_parser("verify", help="Verify headers, sizes, and both CRC32 checksums")
    p_ver.add_argument("firmware", help="Path to .bin file")
    p_ver.set_defaults(func=cmd_verify)

    p_un = sub.add_parser("unpack", help="Extract rootfs.ubifs, filestruct_full.bin, app.ubifs")
    p_un.add_argument("base", help="Path to brazilian_rp2725.bin")
    p_un.add_argument("-o", "--out-dir", default="unpacked")
    p_un.set_defaults(func=cmd_unpack)

    p_pk = sub.add_parser("pack", help="Pack modified UBIFS images into a valid HG6245D .bin")
    p_pk.add_argument("--base", required=True, help="Original brazilian_rp2725.bin")
    p_pk.add_argument("--rootfs", help="Path to custom rootfs.ubifs")
    p_pk.add_argument("--app", help="Path to custom app.ubifs")
    p_pk.add_argument("--filestruct", help="Path to custom filestruct_full.bin")
    p_pk.add_argument("-o", "--output", required=True, help="Output .bin path")
    p_pk.set_defaults(func=cmd_pack)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
