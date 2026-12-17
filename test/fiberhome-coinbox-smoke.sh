#!/bin/sh
# Host-side smoke tests for the FiberHome CGI adapter.
# Run from repository root with: sh test/fiberhome-coinbox-smoke.sh

set -eu
HANDLER="routers/fiberhome-hg6245d/rootfs/www/coinbox/cgi-bin/coinbox"
[ -f "$HANDLER" ] || { echo "Run this test from the repository root." >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/run"
: > "$TMP/config.json"

cat > "$TMP/store.sh" <<'STORE'
RUN_DIR="$TEST_RUN_DIR"
CONFIG_FILE="$TEST_CONFIG_FILE"
SLOT_FILE="$RUN_DIR/slot.state"
store_init() { mkdir -p "$RUN_DIR"; }
now_ts() { date +%s; }
slot_read() {
    SLOT_MAC=""
    SLOT_IP=""
    SLOT_PESOS=0
    SLOT_EXPIRES=0
    SLOT_DEVICE="main"
    if [ -f "$SLOT_FILE" ]; then . "$SLOT_FILE"; fi
}
slot_write() {
    cat > "$SLOT_FILE" <<EOF
SLOT_MAC='$1'
SLOT_IP='$2'
SLOT_PESOS=$3
SLOT_EXPIRES=$4
SLOT_DEVICE='$5'
EOF
}
STORE

invoke() {
    _method="$1"; _path="$2"; _body="$3"; _key="$4"
    _length=${#_body}
    printf '%s' "$_body" | env \
        OPENWIFI_STORE_LIB="$TMP/store.sh" \
        TEST_RUN_DIR="$TMP/run" TEST_CONFIG_FILE="$TMP/config.json" \
        REQUEST_METHOD="$_method" REQUEST_URI="$_path" \
        CONTENT_LENGTH="$_length" REMOTE_ADDR="10.0.0.25" \
        HTTP_X_COINBOX_KEY="$_key" "$HANDLER"
}

assert_contains() {
    case "$1" in *"$2"*) ;; *) echo "FAIL: expected '$2' in response: $1" >&2; exit 1 ;; esac
}

# State endpoint with no active slot.
response="$(invoke GET /api/coin-slot/state '' '')"
assert_contains "$response" '"open":false'

# Payment requires a live slot and adds pesos to its total.
_now="$(date +%s)"
cat > "$TMP/run/slot.state" <<EOF
SLOT_MAC='aa:bb:cc:dd:ee:ff'
SLOT_IP='10.0.0.25'
SLOT_PESOS=0
SLOT_EXPIRES=$((_now + 120))
SLOT_DEVICE='main'
EOF
printf '%s\n' '{"coinbox_secret":"testkey","slot_timeout_sec":60}' > "$TMP/config.json"
response="$(invoke POST /api/coin-payment '{"pesos":5}' testkey)"
assert_contains "$response" '"ok":true'
assert_contains "$response" '"total_pesos":5'

# Wrong key must be rejected when a secret is configured.
response="$(invoke GET /api/coin-slot/state '' wrongkey)"
assert_contains "$response" '403 Forbidden'

# Heartbeat writes the five-column status record consumed by agent.sh.
response="$(invoke POST /api/heartbeat '{"deviceId":"test-node","fw":"1.0.0","rssi":-55}' testkey)"
assert_contains "$response" '"ok":true'
[ -s "$TMP/run/coinbox_test-node.hb" ] || { echo "FAIL: heartbeat file missing" >&2; exit 1; }

# Malformed payment data must be rejected.
response="$(invoke POST /api/coin-payment '{"pesos":"bad"}' testkey)"
assert_contains "$response" '400 Bad Request'

echo "PASS: state, payment, secret rejection, heartbeat, malformed payment"
