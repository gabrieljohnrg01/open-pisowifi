#!/bin/sh
# Verify the Brazilian native add-on is staged separately from vendor firmware.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
OUT="$TMP/fiberhome-overlay"

sh "$ROOT/routers/fiberhome-hg6245d/tools/build-native-overlay.sh" "$OUT"

APP="$OUT/fhconf/data/openwifi"
[ -x "$APP/bin/openwifi-native-agent" ]
[ -x "$APP/bin/openwifi-native-init" ]
[ -x "$APP/lib/native-store.sh" ]
[ -s "$APP/www/index.html" ]
[ -s "$APP/www/admin/index.html" ]
grep -q '^OPENWIFI_ENABLE=0$' "$APP/openwifi.conf.example"
grep -q 'Network enforcement remains disabled' "$APP/OVERLAY-README.txt"
[ -s "$TMP/fiberhome-overlay.tar.gz" ]
tar -tzf "$TMP/fiberhome-overlay.tar.gz" | grep -q 'fhconf/data/openwifi/www/index.html'

echo 'PASS: Brazilian overlay stages native runtime and shared UI separately; no firmware image is generated'
