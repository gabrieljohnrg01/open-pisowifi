#!/bin/sh
# Host-side smoke tests for the FiberHome CGI adapter using the REAL shared store.
# Run from repository root with: sh test/fiberhome-coinbox-smoke.sh

set -eu
REPO_ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
HANDLER="$REPO_ROOT/routers/fiberhome-hg6245d/rootfs/www/coinbox/cgi-bin/coinbox"
STORE="$REPO_ROOT/common/rootfs/usr/lib/openwifi/store.sh"
[ -f "$HANDLER" ] && [ -f "$STORE" ] || {
    echo "Repository files not found; run this test from the repository checkout." >&2
    exit 1
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/run" "$TMP/data"
printf '%s\n' '{"coinbox_secret":"testkey","slot_timeout_sec":60}' > "$TMP/config.json"

invoke() {
    _method="$1"; _path="$2"; _body="$3"; _key="$4"
    _length=${#_body}
    printf '%s' "$_body" | env \
        OPENWIFI_STORE_LIB="$STORE" \
        OPENWIFI_DIR="$TMP" OPENWIFI_DATA_DIR="$TMP/data" \
        OPENWIFI_RUN_DIR="$TMP/run" OPENWIFI_CONFIG_FILE="$TMP/config.json" \
        REQUEST_METHOD="$_method" REQUEST_URI="$_path" \
        CONTENT_LENGTH="$_length" REMOTE_ADDR="10.0.0.25" \
        HTTP_X_COINBOX_KEY="$_key" "$HANDLER"
}

assert_contains() {
    case "$1" in *"$2"*) ;; *) echo "FAIL: expected '$2' in response: $1" >&2; exit 1 ;; esac
}

# State endpoint with no active slot.
response="$(invoke GET /api/coin-slot/state '' testkey)"
assert_contains "$response" '"open":false'

# Seed a valid slot using the actual shared store file format.
_now="$(date +%s)"
cat > "$TMP/run/slot.state" <<EOF
SLOT_MAC='aa:bb:cc:dd:ee:ff'
SLOT_IP='10.0.0.25'
SLOT_PESOS=0
SLOT_EXPIRES=$((_now + 120))
SLOT_DEVICE='main'
EOF

# Payment writes through the real store.sh slot_write implementation.
response="$(invoke POST /api/coin-payment '{"pesos":5}' testkey)"
assert_contains "$response" '"ok":true'
assert_contains "$response" '"total_pesos":5'
. "$TMP/run/slot.state"
[ "$SLOT_PESOS" -eq 5 ] || { echo "FAIL: shared slot state not updated" >&2; exit 1; }

# Wrong key must be rejected when a secret is configured.
response="$(invoke GET /api/coin-slot/state '' wrongkey)"
assert_contains "$response" '403 Forbidden'

# Missing secret must fail closed rather than expose an unauthenticated API.
printf '%s\n' '{"slot_timeout_sec":60}' > "$TMP/config.json"
response="$(invoke GET /api/coin-slot/state '' testkey)"
assert_contains "$response" '503 Service Unavailable'
printf '%s\n' '{"coinbox_secret":"testkey","slot_timeout_sec":60}' > "$TMP/config.json"

# Heartbeat must be recorded under the shared store's configured RUN_DIR.
response="$(invoke POST /api/heartbeat '{"deviceId":"test-node","fw":"1.0.0","rssi":-55}' testkey)"
assert_contains "$response" '"ok":true'
[ -s "$TMP/run/coinbox_test-node.hb" ] || { echo "FAIL: heartbeat file missing" >&2; exit 1; }

# Malformed payment data must be rejected.
response="$(invoke POST /api/coin-payment '{"pesos":"bad"}' testkey)"
assert_contains "$response" '400 Bad Request'

echo "PASS: actual shared store, state, payment, secret enforcement, heartbeat, malformed payment"
