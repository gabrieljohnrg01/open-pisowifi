#!/usr/bin/env python3
"""Build the HG6245D application volume from the parent platform's current files."""
import argparse
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
from uuid import uuid4

from hg6245d_packager import DATA_START, VOLUME_LIMITS, parse_partition_table
from ubifs_archive import BoundedReader, signature, write_stock, ubifs, walk

HERE = Path(__file__).resolve().parent
PARENT = HERE.parent
BASE = HERE / "base.bin"
SOURCE = PARENT / "custom_system"
OUTPUT = HERE / "OpenPisoWifi.bin"
PACKAGER = HERE / "hg6245d_packager.py"
PARTITIONS = ("rootfs.ubifs", "filestruct_full.bin", "app.ubifs")


def run(*args, cwd=HERE):
    subprocess.run([str(arg) for arg in args], cwd=cwd, check=True)


def split_image(image):
    entries = parse_partition_table(image)
    if tuple(name for name, size in entries) != PARTITIONS:
        raise ValueError("Unexpected firmware partition layout")
    result = {}
    cursor = DATA_START
    for name, size in entries:
        if not 0 < size <= VOLUME_LIMITS[name]:
            raise ValueError(f"Invalid partition size: {name}")
        result[name] = image[cursor:cursor + size]
        if len(result[name]) != size:
            raise ValueError(f"Truncated partition: {name}")
        cursor += size
    if cursor != len(image):
        raise ValueError("Partition lengths do not match image size")
    return result


def read_records(image):
    filesystem = ubifs(BoundedReader(image))
    sb = filesystem.superblock_node
    if (sb.min_io_size, sb.leb_size, sb.max_leb_cnt, sb.fmt_version) != (2048, 126976, 1024, 4):
        raise ValueError("Unexpected HG6245D application UBIFS geometry")
    records = {}
    root = filesystem.master_node
    walk.index(filesystem, root.root_lnum, root.root_offs, records, [])
    return records


def add_application(archive):
    if not (SOURCE / "start.sh").is_file():
        raise FileNotFoundError("Parent custom_system/start.sh is required")
    expected = {}
    for path in [SOURCE, *sorted(SOURCE.rglob("*"))]:
        if path.is_symlink() or path.is_junction():
            raise ValueError(f"Unsupported application symlink or junction: {path}")
        name = "custom" if path == SOURCE else "custom/" + path.relative_to(SOURCE).as_posix()
        member = tarfile.TarInfo(name)
        member.uid = member.gid = 0
        member.mtime = int(path.stat().st_mtime)
        if path.is_dir():
            member.type = tarfile.DIRTYPE
            member.mode = 0o755
            data = None
        elif path.is_file():
            data = path.read_bytes()
            if path.suffix == ".sh" or data.startswith(b"#!"):
                data = data.replace(b"\r\n", b"\n")
            member.mode = 0o755 if data.startswith((b"#!", b"\x7fELF")) or path.suffix == ".sh" else 0o644
            member.size = len(data)
        else:
            raise ValueError(f"Unsupported application path: {path}")
        archive.addfile(member, BytesIO(data) if data is not None else None)
        expected[name] = signature(member, data)
    return expected


def prepare(image, archive_path):
    with tarfile.open(archive_path, "w:gz", format=tarfile.PAX_FORMAT) as archive:
        stock, _ = write_stock(archive, read_records(image), image, exclude_custom=True)
        application = add_application(archive)
    with tarfile.open(archive_path) as archive:
        startup = archive.extractfile("fhshell/initialize.sh")
        if startup is None or b"/fhrom/custom/start.sh" not in startup.read():
            raise ValueError("The base application startup hook is absent")
        observed = {}
        for member in archive:
            if member.name in observed:
                raise ValueError(f"Duplicate archive path: {member.name}")
            payload = archive.extractfile(member).read() if member.isfile() else None
            observed[member.name] = signature(member, payload)
    expected = {**stock, **application}
    if observed != expected:
        raise ValueError("Filesystem archive verification failed")
    print(f"Verified staging archive: {len(stock)} base paths, {len(application)} application paths", flush=True)
    return expected


def verify_volume(image, expected):
    # A reconstructed tar traverses the new UBIFS and records content, mode, owner and link metadata.
    with tarfile.open(fileobj=BytesIO(), mode="w", format=tarfile.PAX_FORMAT) as archive:
        actual, _ = write_stock(archive, read_records(image), image)
    # mkfs.ubifs can round timestamps. Compare the remaining filesystem metadata and file bytes.
    def semantic(item):
        return item[:7] + item[8:]
    if actual.keys() != expected.keys():
        raise ValueError("Rebuilt filesystem path list differs from the staging archive")
    differences = [name for name in expected if semantic(expected[name]) != semantic(actual[name])]
    if differences:
        raise ValueError("Rebuilt filesystem content or metadata differs: " + ", ".join(differences[:10]))
    print(f"Verified rebuilt UBIFS content and metadata: {len(actual)} paths", flush=True)


def verify_package(rebuilt, base, original):
    parts = split_image(rebuilt)
    if parts["rootfs.ubifs"] != original["rootfs.ubifs"] or parts["filestruct_full.bin"] != original["filestruct_full.bin"]:
        raise ValueError("Base boot or middle partition changed")
    for start, end in ((0, 0x5A), (0x62, 0x166), (0x16A, 0x200)):
        if rebuilt[start:end] != base[start:end]:
            raise ValueError("Unexpected change to base firmware header metadata")
    return parts["app.ubifs"]


def publish_image(data):
    # Create the final file in the destination directory so it inherits that directory's ACL.
    temporary = HERE / f".output-{uuid4().hex}.bin"
    try:
        with temporary.open("xb") as stream:
            stream.write(data)
        if temporary.read_bytes() != data:
            raise ValueError("Output copy differs from the verified image")
        temporary.replace(OUTPUT)
    finally:
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify the base and prepare the filesystem archive without invoking WSL")
    parser.add_argument("--verify-existing", action="store_true", help="Verify the existing BIN against the current application and refresh its inherited file permissions")
    parser.add_argument("--no-assemble", action="store_true", help="Use the current custom_system directory without refreshing generated files")
    args = parser.parse_args()

    run(sys.executable, PACKAGER, "verify", BASE)
    base = BASE.read_bytes()
    original = split_image(base)
    if not args.no_assemble and not args.verify_existing:
        run(sys.executable, PARENT / "assemble-full.py", cwd=PARENT)
    with tempfile.TemporaryDirectory(prefix=".build-", dir=HERE) as directory:
        work = Path(directory)
        archive = work / "application.tar.gz"
        expected = prepare(original["app.ubifs"], archive)
        if args.verify_existing:
            run(sys.executable, PACKAGER, "verify", OUTPUT)
            data = OUTPUT.read_bytes()
            app = verify_package(data, base, original)
            verify_volume(app, expected)
            publish_image(data)
            print(f"Verified existing firmware: {OUTPUT}")
            print(f"SHA-256: {sha256(data).hexdigest()}")
            return
        if args.check:
            print("Base and latest application inputs verified.")
            return
        run("wsl", "-u", "root", "--", "bash", "./build-ubifs.sh", work.name)
        volume = work / "app.ubifs"
        app = volume.read_bytes()
        if len(app) > VOLUME_LIMITS["app.ubifs"] or len(app) % 126976:
            raise ValueError("Application volume exceeds its capacity or is not LEB-aligned")
        verify_volume(app, expected)
        candidate = work / "OpenPisoWifi.bin"
        run(sys.executable, PACKAGER, "pack", "--base", BASE, "--app", volume, "-o", candidate)
        run(sys.executable, PACKAGER, "verify", candidate)
        rebuilt = candidate.read_bytes()
        if verify_package(rebuilt, base, original) != app:
            raise ValueError("Packaged application does not match the verified volume")
        publish_image(rebuilt)
    print(f"Build complete: {OUTPUT}")
    print(f"SHA-256: {sha256(OUTPUT.read_bytes()).hexdigest()}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Build failed: {error}", file=sys.stderr)
        sys.exit(1)
