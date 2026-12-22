#!/bin/sh
# Apply deliberate firmware default changes without resetting unrelated saved settings.
set -eu
root=$1
data=$2
defaults=$root/etc/openwifi/config.default.json
previous=$root/etc/openwifi/config.previous-default.json
baseline=$data/config.defaults.json
config=$data/config.json
pending=$data/config.merge.$$
next_baseline=$data/config.defaults.$$
umask 077
trap 'rm -f "$pending" "$next_baseline"' EXIT
[ -r "$defaults" ] || exit 1

if [ ! -f "$config" ]; then
    if grep -q '"__ADMIN_PASSWORD__"' "$defaults"; then
        password=$(dd if=/dev/urandom bs=16 count=1 2>/dev/null | od -x | awk 'NF>1 {for(i=2;i<=NF;i++) printf "%s", $i}' | tr 'A-F' 'a-f')
        [ "${#password}" -eq 32 ] || exit 1
        sed "s/__ADMIN_PASSWORD__/$password/g" "$defaults" > "$pending"
    else
        cp "$defaults" "$pending"
    fi
elif [ -r "$baseline" ] && cmp -s "$baseline" "$defaults"; then
    exit 0
else
    [ ! -r "$baseline" ] || previous=$baseline
    [ -r "$previous" ] || exit 1
    LC_ALL=C OPENWIFI_JSON_MERGE=1 awk -f "$root/usr/lib/openwifi/bin/jsonfilter.awk" "$previous" "$defaults" "$config" > "$pending"
fi
[ -s "$pending" ] || exit 1
cp "$defaults" "$next_baseline"
mv "$pending" "$config"
mv "$next_baseline" "$baseline"
printf 'OpenPisoWiFi firmware defaults applied.\n'
