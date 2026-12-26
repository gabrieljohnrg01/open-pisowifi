#!/usr/bin/env bash
# OpenPisoWiFi Orange Pi Edition ImageBuilder script (Linux / WSL2)
# Merges common/rootfs + orangepi/rootfs and builds a flashable SD-card .img.gz.
#
# Default: Orange Pi One (Allwinner H3 — sunxi/cortexa7)

set -euo pipefail

OPENWRT_VER="${OPENWRT_VER:-24.10.5}"
TARGET="${TARGET:-sunxi}"
SUBTARGET="${SUBTARGET:-cortexa7}"
PROFILE="${PROFILE:-xunlong_orangepi-one}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORK_DIR="${SCRIPT_DIR}/work"
OUT_DIR="${SCRIPT_DIR}/out"
IB_NAME="openwrt-imagebuilder-${OPENWRT_VER}-${TARGET}-${SUBTARGET}.Linux-x86_64"
IB_ARCHIVE="${IB_NAME}.tar.zst"
IB_URL="https://downloads.openwrt.org/releases/${OPENWRT_VER}/targets/${TARGET}/${SUBTARGET}/${IB_ARCHIVE}"

mkdir -p "$WORK_DIR" "$OUT_DIR"

if [ ! -d "${WORK_DIR}/${IB_NAME}" ]; then
  echo "Downloading OpenWrt ImageBuilder ${OPENWRT_VER} (${TARGET}/${SUBTARGET})..."
  curl -fL "$IB_URL" -o "${WORK_DIR}/${IB_ARCHIVE}"
  tar --zstd -xf "${WORK_DIR}/${IB_ARCHIVE}" -C "$WORK_DIR"
fi

# Merge common/rootfs + orangepi/rootfs
STAGE_FILES="${WORK_DIR}/files"
rm -rf "$STAGE_FILES"
mkdir -p "$STAGE_FILES"
cp -a "${REPO_ROOT}/common/rootfs/." "$STAGE_FILES/"
cp -a "${SCRIPT_DIR}/rootfs/." "$STAGE_FILES/"

# Production build hardening (minify JS/CSS/HTML + strip shell comments)
if command -v node >/dev/null 2>&1; then
  node "${REPO_ROOT}/common/harden-build.mjs" "$STAGE_FILES"
fi

# Verify all shell scripts parse cleanly after hardening
mkdir -p "${STAGE_FILES}/etc/openwifi"
git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null > "${STAGE_FILES}/etc/openwifi/version" || echo "dev" > "${STAGE_FILES}/etc/openwifi/version"
for s in "${STAGE_FILES}"/etc/uci-defaults/* "${STAGE_FILES}"/usr/lib/openwifi/*.sh "${STAGE_FILES}"/www/cgi-bin/* "${STAGE_FILES}"/www/coinbox/cgi-bin/*; do
  [ -f "$s" ] && /bin/sh -n "$s"
done

chmod +x \
  "${STAGE_FILES}"/etc/uci-defaults/* \
  "${STAGE_FILES}"/etc/init.d/* \
  "${STAGE_FILES}"/usr/lib/openwifi/*.sh \
  "${STAGE_FILES}"/www/cgi-bin/* \
  "${STAGE_FILES}"/www/coinbox/cgi-bin/*

PACKAGES="\
  -dnsmasq \
  dnsmasq-full \
  uhttpd \
  curl \
  conntrack \
  ip-tiny \
  tc-tiny \
  kmod-ifb \
  kmod-sched-core \
  kmod-sched-cake \
  kmod-wireguard \
  wireguard-tools \
  jsonfilter \
  jshn \
  ca-bundle \
  coreutils-base64 \
  gpiod-tools \
  kmod-usb-net \
  kmod-usb-net-rtl8152 \
  kmod-usb-net-asix \
  kmod-usb-net-asix-ax88179 \
  kmod-usb-net-cdc-ether"

echo "Building Orange Pi SD-card image for profile: ${PROFILE}..."
make -C "${WORK_DIR}/${IB_NAME}" image \
  PROFILE="${PROFILE}" \
  PACKAGES="${PACKAGES}" \
  FILES="${STAGE_FILES}" \
  BIN_DIR="${OUT_DIR}"

echo "Done! Orange Pi SD-card images are in: ${OUT_DIR}"
ls -lh "${OUT_DIR}"/*.img.gz 2>/dev/null || ls -lh "${OUT_DIR}"
