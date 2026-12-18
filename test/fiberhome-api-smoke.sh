#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
API="$ROOT/routers/fiberhome-hg6245d/rootfs/www/openwifi/cgi-bin/api"
LIB="$ROOT/routers/fiberhome-hg6245d/rootfs/usr/lib/openwifi"
TMP="\${TMPDIR:-/tmp}/openwifi-api-test-$$"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/run"
printf 'test-secret-123\n' > "$TMP/device.secret"
export OPENWIFI_HOME="$TMP" OPENWIFI_RUN_DIR="$TMP/run" OPENWIFI_LIB_DIR="$LIB" OPENWIFI_SECRET_FILE="$TMP/device.secret"
call_api() {
    _method="$1"; _path="$2"; _body="\${3:-}"; _secret="\${4:-test-secret-123}"
    printf '%s' "$_body" | env REQUEST_METHOD="$_method" PATH_INFO="$_path" QUERY_STRING='' CONTENT_LENGTH="\${#_body}" HTTP_X_OPENWIFI_SECRET="$_secret" "$API"
}
_health=$(call_api GET /api/health)
printf '%s' "$_health" | grep -q '"service":"openpisowifi"'
_blocked=$(call_api POST /api/coin-payment 'mac=02%3A11%3A22%3A33%3A44%3A55&ip=192.168.1.20&pesos=5&minutes=30')
printf '%s' "$_blocked" | grep -q 'internet_unavailable_payment_blocked'
_denied=$(call_api POST /api/heartbeat 'deviceId=main&mac=02%3A11%3A22%3A33%3A44%3A55' 'wrong-secret')
printf '%s' "$_denied" | grep -q 'unauthorized'
printf '1\n' > "$TMP/run/wan.online"
_paid=$(call_api POST /api/coin-payment 'deviceId=main&mac=02:11:22:33:44:55&ip=192.168.1.20&pesos=5&minutes=30')
printf '%s' "$_paid" | grep -q '"ok":true'
[ -f "$TMP/data/sessions/02_11_22_33_44_55.sess" ]
grep -q ',coin,5,30,main$' "$TMP/data/sales.csv"
_hb=$(call_api POST /api/heartbeat 'deviceId=main&mac=02:11:22:33:44:55')
printf '%s' "$_hb" | grep -q '"ok":true'
[ -f "$TMP/run/coinbox_main.hb" ]
echo 'PASS: health, WAN fail-closed, secret enforcement, payment/session/sales, heartbeat'
