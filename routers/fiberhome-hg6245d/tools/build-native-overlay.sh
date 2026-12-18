#!/bin/sh
# Stage an additive OpenPisoWiFi app overlay for the Brazilian HG6245D.
# This does not modify, repack, sign or flash the vendor firmware image.
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)"
TARGET_DIR="$REPO_ROOT/routers/fiberhome-hg6245d"
COMMON_WWW="$REPO_ROOT/common/rootfs/www"
OUT_ARG="${1:-$REPO_ROOT/build/fiberhome-hg6245d-brazil-overlay}"
OUT="$(mkdir -p "$(dirname "$OUT_ARG")" && CDPATH= cd -- "$(dirname "$OUT_ARG")" && pwd)/$(basename "$OUT_ARG")"
APP="$OUT/fhconf/data/openwifi"

for path in \
    "$TARGET_DIR/rootfs/usr/lib/openwifi/fiberhome-platform.sh" \
    "$TARGET_DIR/rootfs/usr/lib/openwifi/native-store.sh" \
    "$TARGET_DIR/rootfs/usr/sbin/openwifi-native-agent" \
    "$TARGET_DIR/rootfs/etc/init.d/openwifi-native" \
    "$TARGET_DIR/rootfs/etc/openwifi/fiberhome.conf.example" \
    "$COMMON_WWW/index.html" \
    "$COMMON_WWW/admin/index.html" \
    "$COMMON_WWW/assets" \
    "$TARGET_DIR/rootfs/www/openwifi/cgi-bin/api"; do
    [ -e "$path" ] || { echo "Missing required source: $path" >&2; exit 1; }
done

rm -rf "$OUT"
mkdir -p "$APP/lib" "$APP/bin" "$APP/www/admin" "$APP/www/assets" "$APP/www/cgi-bin"

install -m 0755 "$TARGET_DIR/rootfs/usr/lib/openwifi/fiberhome-platform.sh" "$APP/lib/"
install -m 0755 "$TARGET_DIR/rootfs/usr/lib/openwifi/native-store.sh" "$APP/lib/"
install -m 0755 "$TARGET_DIR/rootfs/usr/sbin/openwifi-native-agent" "$APP/bin/"
install -m 0755 "$TARGET_DIR/rootfs/etc/init.d/openwifi-native" "$APP/bin/openwifi-native-init"
install -m 0600 "$TARGET_DIR/rootfs/etc/openwifi/fiberhome.conf.example" "$APP/openwifi.conf.example"
install -m 0755 "$TARGET_DIR/rootfs/www/openwifi/cgi-bin/api" "$APP/www/cgi-bin/api"
install -m 0644 "$COMMON_WWW/index.html" "$APP/www/index.html"
install -m 0644 "$COMMON_WWW/admin/index.html" "$APP/www/admin/index.html"
cp -R "$COMMON_WWW/assets/." "$APP/www/assets/"
find "$APP/www/assets" -type f -exec chmod 0644 {} \;

cat > "$APP/OVERLAY-README.txt" <<'TXT'
OpenPisoWiFi native application overlay for the Brazilian FiberHome HG6245D.

Contents:
  lib/       Native platform and POSIX file-store libraries
  bin/       Native state agent and opt-in init wrapper
  www/       Shared OpenPisoWiFi static customer/admin UI and CGI API
  openwifi.conf.example  Disabled-by-default runtime configuration

Staging target is not yet verified. /fhconf/data/openwifi is a candidate
based on firmware strings; its live mount, free space, write access and
persistence have NOT been verified on the router.

This overlay is not a firmware image and is not directly installable through
the vendor firmware-upgrade page. The static UI requires a verified HTTP
server/document-root/CGI mapping. The portal API and firewall adapter are not
active in this baseline. Network enforcement remains disabled.

Do not register the init wrapper in the vendor rc3.d sequence yet. Do not
modify GPON, OMCI, bridge, VLAN, DHCP, Wi-Fi, routing or vendor firewall state.
Do not flash any file in this overlay.
TXT

(
    cd "$OUT"
    find fhconf -type f -print | LC_ALL=C sort | while IFS= read -r file; do
        sha256sum "$file"
    done > MANIFEST.sha256
    tar -czf "../$(basename "$OUT").tar.gz" fhconf MANIFEST.sha256
)

echo "Overlay staged at: $OUT"
echo "Archive created at: $(dirname "$OUT")/$(basename "$OUT").tar.gz"
echo "This is an application overlay only; it is not a firmware image."
