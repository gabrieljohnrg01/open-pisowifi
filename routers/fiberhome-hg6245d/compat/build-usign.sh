#!/bin/sh
# Build the upstream OpenWrt signature verifier using a soft-float ARM toolchain.
set -eu
[ "$#" -eq 1 ] || { echo 'Usage: build-usign.sh PATH_TO_UPSTREAM_USIGN_SOURCE' >&2; exit 2; }
source=$(cd "$1" && pwd -P)
[ -r "$source/CMakeLists.txt" ] || exit 2
here=$(cd "$(dirname "$0")" && pwd -P)
command -v arm-linux-gnueabi-gcc >/dev/null
command -v cmake >/dev/null
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
cmake -S "$source" -B "$build" -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_C_COMPILER=arm-linux-gnueabi-gcc -DCMAKE_C_FLAGS='-Os -march=armv7-a -mfloat-abi=soft' -DCMAKE_EXE_LINKER_FLAGS=-static
cmake --build "$build"
[ -x "$build/usign" ]
arm-linux-gnueabi-readelf -h "$build/usign" | grep -q 'Machine:.*ARM'
if arm-linux-gnueabi-readelf -l "$build/usign" | grep -q 'INTERP'; then echo 'Expected a static executable' >&2; exit 1; fi
cp "$build/usign" "$here/usign"
chmod 755 "$here/usign"
printf 'Built %s\n' "$here/usign"
