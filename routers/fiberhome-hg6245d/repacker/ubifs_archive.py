"""Read UBIFS files and preserve their filesystem metadata in a tar archive."""
from collections import Counter
from hashlib import sha256
from io import BytesIO
import stat
import struct
import tarfile
import zlib

from ubireader.ubifs import ubifs, walk
from ubireader.ubifs.defines import UBIFS_BLOCK_SIZE, UBIFS_DATA_KEY, UBIFS_S_KEY_BLOCK_BITS
from ubireader.ubifs.misc import decompress

class BoundedReader:
    def __init__(self, data):
        self.buffer = BytesIO(data)
        self.size = len(data)
        self.last = 0

    def reset(self):
        self.buffer.seek(0)

    def seek(self, start):
        self.buffer.seek(start)

    def tell(self):
        return self.buffer.tell()

    def read(self, size):
        self.last = self.tell()
        return self.buffer.read(max(0, min(size, self.size - self.last)))

    def last_read_addr(self):
        return self.last


def read_file(record, image):
    ino = record["ino"]
    payload = bytearray(ino.size)
    first_key = UBIFS_DATA_KEY << UBIFS_S_KEY_BLOCK_BITS
    seen = set()
    for data in record.get("data", []):
        index = data.key["khash"] - first_key
        position = index * UBIFS_BLOCK_SIZE
        if index in seen or not 0 <= position < ino.size:
            raise ValueError(f"Invalid data index for inode {ino.key['ino_num']}")
        seen.add(index)
        start = data.offset - 48
        end = data.offset + data.compr_len
        _, checksum, _, length, kind, _, _ = struct.unpack_from("<IIQIBBH", image, start)
        if kind != 1 or length != end - start or (~zlib.crc32(image[start + 8:end]) & 0xffffffff) != checksum:
            raise ValueError("Stock UBIFS data node failed verification")
        block = decompress(data.compr_type, data.size, image[data.offset:end])
        if block is None or len(block) != data.size or len(block) > UBIFS_BLOCK_SIZE:
            raise ValueError("Unable to decode a stock UBIFS data block")
        limit = min(len(block), ino.size - position)
        payload[position:position + limit] = block[:limit]
    return payload


def write_stock(archive, records, image, exclude_custom=False):
    expected = {}
    first_regular = {}
    visited_directories = set()
    counts = Counter()

    def visit(name, number):
        if exclude_custom and (name == "custom" or name.startswith("custom/")):
            return
        if name in expected:
            raise ValueError(f"Duplicate stock path {name}")
        record = records[number]
        ino = record["ino"]
        if record.get("xent") or ino.xattr_cnt:
            raise ValueError(f"Unsupported extended attributes on {name}")
        entry = tarfile.TarInfo(name)
        entry.mode = stat.S_IMODE(ino.mode)
        entry.uid = ino.uid
        entry.gid = ino.gid
        entry.mtime = ino.mtime_sec
        if ino.mtime_nsec:
            entry.pax_headers["mtime"] = f"{ino.mtime_sec}.{ino.mtime_nsec:09d}"
        payload = None
        if stat.S_ISREG(ino.mode):
            if number in first_regular:
                entry.type = tarfile.LNKTYPE
                entry.linkname = first_regular[number]
            else:
                entry.type = tarfile.REGTYPE
                entry.size = ino.size
                payload = read_file(record, image)
                if ino.nlink > 1:
                    first_regular[number] = name
        elif stat.S_ISDIR(ino.mode):
            if number in visited_directories:
                raise ValueError(f"Repeated directory inode {number}")
            visited_directories.add(number)
            entry.type = tarfile.DIRTYPE
        elif stat.S_ISLNK(ino.mode):
            entry.type = tarfile.SYMTYPE
            entry.linkname = ino.data[:ino.size].decode("utf-8")
        elif stat.S_ISCHR(ino.mode) or stat.S_ISBLK(ino.mode):
            entry.type = tarfile.CHRTYPE if stat.S_ISCHR(ino.mode) else tarfile.BLKTYPE
            dev, = struct.unpack_from("<I", ino.data)
            entry.devmajor = (dev >> 8) & 0xfff
            entry.devminor = (dev & 0xff) | ((dev >> 12) & 0xfff00)
        elif stat.S_ISFIFO(ino.mode):
            entry.type = tarfile.FIFOTYPE
        else:
            raise ValueError(f"Unsupported stock inode type for {name}: {ino.mode:o}")

        archive.addfile(entry, BytesIO(payload) if payload is not None else None)
        expected[name] = signature(entry, payload)
        counts[entry.type] += 1
        if entry.isdir():
            for dent in sorted(record.get("dent", []), key=lambda item: item.name):
                if dent.name in (".", "..", "") or "/" in dent.name or "\\" in dent.name:
                    raise ValueError(f"Invalid stock directory entry {dent.name!r}")
                child = dent.name if name == "." else f"{name}/{dent.name}"
                visit(child, dent.inum)

    visit(".", 1)
    return expected, counts


def signature(entry, payload):
    return (
        entry.type, entry.mode, entry.uid, entry.gid, entry.linkname,
        entry.devmajor, entry.devminor, entry.pax_headers.get("mtime", str(entry.mtime)),
        sha256(payload).hexdigest() if payload is not None else None,
    )

