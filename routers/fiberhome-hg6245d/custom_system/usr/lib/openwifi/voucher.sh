#!/bin/sh
set -eu

app=$(cd "$(dirname "$0")" && pwd)
. "$app/store.sh"
minutes=${1:-}
case "$minutes" in ''|*[!0-9]*) echo 'Usage: voucher.sh MINUTES (1-480)' >&2; exit 2;; esac
if [ "${#minutes}" -gt 3 ] || [ "$minutes" -lt 1 ] || [ "$minutes" -gt 480 ]; then
    echo 'Usage: voucher.sh MINUTES (1-480)' >&2
    exit 2
fi
open_store
count=$(find "$state/vouchers" -type f | wc -l)
[ "$count" -lt 128 ] || { echo 'Voucher limit reached.' >&2; exit 1; }
create_voucher "$(( $(expr "$minutes" + 0) * 60 ))"

