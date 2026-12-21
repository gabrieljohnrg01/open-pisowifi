#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
[ "$#" -eq 1 ] || exit 2
case "$1" in .build-*) ;; *) exit 2;; esac
case "$1" in */*) exit 2;; esac
work="$here/$1"
[ -f "$work/application.tar.gz" ] || exit 1
command -v mkfs.ubifs >/dev/null || { echo 'Install mtd-utils in WSL first.' >&2; exit 1; }
[ "$(id -u)" = 0 ] || { echo 'Root is needed to restore filesystem ownership.' >&2; exit 1; }
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/rootfs"
tar --numeric-owner -xzpf "$work/application.tar.gz" -C "$scratch/rootfs"
[ -x "$scratch/rootfs/custom/start.sh" ] || exit 1
mkfs.ubifs -r "$scratch/rootfs" -m 2048 -e 126976 -c 1024 -x zlib -o "$scratch/app.ubifs"
cp "$scratch/app.ubifs" "$work/app.ubifs"
