#!/bin/sh
# Host-side smoke test for the native store and agent's local-state functions.
set -eu
BASE="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

OPENWIFI_HOME="$TMP/home"
OPENWIFI_DATA_DIR="$TMP/home/data"
OPENWIFI_RUN_DIR="$TMP/run"
export OPENWIFI_HOME OPENWIFI_DATA_DIR OPENWIFI_RUN_DIR
. "$BASE/routers/fiberhome-hg6245d/rootfs/usr/lib/openwifi/native-store.sh"
ow_store_init

MAC='aa:bb:cc:dd:ee:ff'
NOW="$(ow_now)"
ow_session_write "$MAC" '192.168.1.25' active "$((NOW + 120))" 120 1024 512 0 0
ow_session_load "$MAC"
[ "$MAC" = 'aa:bb:cc:dd:ee:ff' ]
[ "$IP" = '192.168.1.25' ]
[ "$STATE" = active ]
[ "$(ow_session_remaining)" -gt 0 ]

ow_slot_write "$MAC" '192.168.1.25' 5 "$((NOW + 60))" main
ow_slot_read
[ "$SLOT_MAC" = "$MAC" ]
[ "$SLOT_PESOS" = 5 ]

ow_sales_record "$MAC" coin 5 10 slot
[ "$(wc -l < "$SALES_LOG")" -eq 2 ]

ow_session_write "$MAC" '192.168.1.25' active "$((NOW - 10))" 0 1024 512 0 0
ow_expire_sessions
if ow_session_load "$MAC"; then
    echo 'FAIL: expired session remained' >&2
    exit 1
fi

if grep -Eq '(^|[[:space:]])(nft|uci|procd|ifup|ifdown)[[:space:]]' "$BASE/routers/fiberhome-hg6245d/rootfs/usr/sbin/openwifi-native-agent"; then
    echo 'FAIL: native agent contains OpenWrt/network-control invocation' >&2
    exit 1
fi

echo 'PASS: native store, session lifecycle, slot state, sales log, network controls disabled'
