# HG6245D RP2725 firmware repacker

Double-click `build_firmware.bat` to build the current parent OpenPisoWiFi project. The script refreshes the generated application using `../assemble-full.py` and reads `../custom_system` on every run.

## Files

- `base.bin` is a snapshot of the parent firmware image previously boot-tested on the HG6245D. It supplies the existing hardware metadata, boot filesystem, middle payload and application startup hook.
- `hg6245d_packager.py` is the existing partition and CRC packager adapted to preserve the base hardware header.
- `ubifs_archive.py` is the metadata-preserving UBIFS reader.
- `rebuild.py` assembles the application, verifies the archive, runs the build and verifies the finished firmware.
- `build-ubifs.sh` builds the application filesystem in WSL using the verified RP2725 geometry.
- `OpenPisoWifi.bin` is the output created after successful verification.

## Requirements

The same Windows Python and WSL environment used for the earlier HG6245D builds is required. Install the Python dependency with `python -m pip install -r requirements.txt` if it is missing. WSL needs `mkfs.ubifs` from `mtd-utils`.

Use `python rebuild.py --check` to validate the base image and current application archive without compiling a BIN. For intentional direct edits to the generated `custom_system/full` tree, `python rebuild.py --no-assemble` packages the current tree. Normally, update the parent compatibility source and shared application source first so the assembler regenerates the latest content.

The checked build verifies the reconstructed application paths, contents, ownership, permissions and links, then verifies both package CRCs, the partition sizes, and the base header metadata. A new output is published only after all checks pass. Upgrade acceptance and runtime behavior require testing on the target device.

Run `verify_firmware.bat` to verify an existing output against the current source and refresh its inherited Windows file permissions. This does not need WSL.
