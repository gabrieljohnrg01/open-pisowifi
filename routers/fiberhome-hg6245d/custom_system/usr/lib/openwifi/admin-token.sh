#!/bin/sh
set -eu

app=$(cd "$(dirname "$0")" && pwd -P)
. "$app/store.sh"
open_store
file=$state/admin.token
if [ ! -f "$file" ]; then
    token=$(dd if=/dev/urandom bs=16 count=1 2>/dev/null | od -x |
        awk 'NF > 1 { for (i = 2; i <= NF; i++) printf "%s", $i }' | tr 'A-F' 'a-f')
    valid_code "$token" || exit 1
    printf '%s\n' "$token" > "$file"
fi
IFS= read -r token < "$file"
valid_code "$token" || exit 1
printf '%s\n' "$token"
