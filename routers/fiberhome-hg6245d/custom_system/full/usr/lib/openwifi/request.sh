#!/bin/sh
set -eu

root=${OPENWIFI_ROOT:?}
export OPENWIFI_LIB_DIR="$root/usr/lib/openwifi"
export OPENWIFI_DIR=${OPENWIFI_DIR:?}
export OPENWIFI_RUN_DIR=${OPENWIFI_STATE:?}
export PATH="$OPENWIFI_LIB_DIR/bin:$PATH"
export REQUEST_METHOD= QUERY_STRING= CONTENT_LENGTH=0 HTTP_AUTHORIZATION= HTTP_X_COINBOX_KEY= HTTP_HOST= REMOTE_ADDR= REQUEST_URI=
cr=$(printf '\r')

response() {
    printf 'HTTP/1.1 %s\r\nContent-Type: %s\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n' "$1" "$2"
}
body_drained=0
plain() {
    if [ "${REQUEST_METHOD:-}" = POST ] && [ "${CONTENT_LENGTH:-0}" -gt 0 ] && [ "$body_drained" -eq 0 ]; then
        body_drained=1
        dd bs=1 count="$CONTENT_LENGTH" of=/dev/null 2>/dev/null || true
    fi
    response "$1" 'application/json'
    printf '\r\n{"error":"%s"}\n' "$2"
}
static() {
    response '200 OK' "$2"
    printf '\r\n'
    cat "$root/www/$1"
}

# The native listener supplies the socket peer as eight hex digits.
peer=${1:-}
case "$peer" in *[!0-9a-f]*|'') plain '400 Bad Request' 'Missing socket peer'; exit;; esac
[ "${#peer}" -eq 8 ] || { plain '400 Bad Request' 'Invalid socket peer'; exit; }
REMOTE_ADDR=$(printf '%d.%d.%d.%d' "0x$(printf '%s' "$peer" | cut -c1-2)" "0x$(printf '%s' "$peer" | cut -c3-4)" "0x$(printf '%s' "$peer" | cut -c5-6)" "0x$(printf '%s' "$peer" | cut -c7-8)")
IFS=' ' read -r -n 1025 REQUEST_METHOD REQUEST_URI version || exit 0
version=${version%"$cr"}
case "$version" in HTTP/1.0|HTTP/1.1) ;; *) plain '400 Bad Request' 'Invalid HTTP request'; exit;; esac
case "$REQUEST_METHOD" in GET|POST) ;; *) plain '405 Method Not Allowed' 'Invalid HTTP method'; exit;; esac
path=${REQUEST_URI%%\?*}
case "$REQUEST_URI" in *\?*) QUERY_STRING=${REQUEST_URI#*\?};; esac
length_seen=0; auth_seen=0; key_seen=0; count=0
while IFS= read -r -n 2049 line; do
    line=${line%"$cr"}
    [ -z "$line" ] && break
    count=$((count+1))
    if [ "$count" -gt 32 ] || [ "${#line}" -gt 2048 ]; then plain '431 Request Header Fields Too Large' 'Invalid headers'; exit; fi
    case "$line" in
        [Cc][Oo][Nn][Tt][Ee][Nn][Tt]-[Ll][Ee][Nn][Gg][Tt][Hh]:*)
            [ "$length_seen" -eq 0 ] || { plain '400 Bad Request' 'Duplicate content length'; exit; }
            length_seen=1
            CONTENT_LENGTH=$(printf '%s' "${line#*:}" | tr -d ' \t')
            case "$CONTENT_LENGTH" in ''|*[!0-9]*) plain '400 Bad Request' 'Invalid content length'; exit;; esac
            _max_len=16384
            [ "$path" = /cgi-bin/coinbox-ota ] && _max_len=524288
            if [ "${#CONTENT_LENGTH}" -gt 7 ] || [ "$CONTENT_LENGTH" -gt "$_max_len" ]; then plain '413 Payload Too Large' 'Payload too large'; exit; fi
            ;;
        [Aa][Uu][Tt][Hh][Oo][Rr][Ii][Zz][Aa][Tt][Ii][Oo][Nn]:*)
            [ "$auth_seen" -eq 0 ] || { plain '400 Bad Request' 'Duplicate authorization'; exit; }; auth_seen=1
            HTTP_AUTHORIZATION=$(printf '%s' "${line#*:}" | sed 's/^[ \t]*//');;
        [Xx]-[Cc][Oo][Ii][Nn][Bb][Oo][Xx]-[Kk][Ee][Yy]:*)
            [ "$key_seen" -eq 0 ] || { plain '400 Bad Request' 'Duplicate coinbox key'; exit; }; key_seen=1
            HTTP_X_COINBOX_KEY=$(printf '%s' "${line#*:}" | sed 's/^[ \t]*//');;
        [Hh][Oo][Ss][Tt]:*)
            HTTP_HOST=$(printf '%s' "${line#*:}" | tr -d ' \t');;
        [Tt][Rr][Aa][Nn][Ss][Ff][Ee][Rr]-[Ee][Nn][Cc][Oo][Dd][Ii][Nn][Gg]:*) plain '400 Bad Request' 'Unsupported transfer encoding'; exit;;
    esac
done

if [ "${OPENWIFI_COINBOX_ONLY:-0}" = 1 ]; then
    case "$path" in
        /api/coin-slot/state|/api/coin-payment|/api/heartbeat|/api/ota)
            handler="$root/www/cgi-bin/coinbox.sh"
            ;;
        *) plain '404 Not Found' 'Unknown coinbox route'; exit;;
    esac
else
if [ "${OPENWIFI_GUEST_ONLY:-0}" = 1 ] && [ "$REQUEST_METHOD" = GET ]; then
    case "$HTTP_HOST" in
        ''|10.0.0.1|10.0.0.1:80|10.0.0.1:8790) ;;
        *)
            printf 'HTTP/1.1 302 Found\r\nLocation: http://10.0.0.1/\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n'
            exit;;
    esac
fi
case "$REQUEST_METHOD $path" in
    'GET /') static index.html 'text/html; charset=UTF-8'; exit;;
    'GET /admin'|'GET /admin/') static admin/index.html 'text/html; charset=UTF-8'; exit;;
    'GET /assets/portal.css') static assets/portal.css 'text/css; charset=UTF-8'; exit;;
    'GET /assets/logo.svg') static assets/logo.svg 'image/svg+xml'; exit;;
    'GET /assets/admin.js') static assets/admin.js 'text/javascript; charset=UTF-8'; exit;;
    'GET /assets/portal.js') static assets/portal.js 'text/javascript; charset=UTF-8'; exit;;
esac
case "$path" in
    /cgi-bin/api|/cgi-bin/admin|/cgi-bin/capport|/cgi-bin/coinbox-ota) handler="$root/www$path.sh";;
    *)
        if [ "${OPENWIFI_GUEST_ONLY:-0}" = 1 ] && [ "$REQUEST_METHOD" = GET ]; then
            printf 'HTTP/1.1 302 Found\r\nLocation: http://10.0.0.1/\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n'
        else plain '404 Not Found' 'Route not found'; fi
        exit;;
esac

# Network-dependent actions require a verified RP2725 enforcement adapter.
# The shared dashboard, rates, accounts and signed licensing remain available.
action=$(printf '%s' "$QUERY_STRING" | tr '&' '\n' | awk -F= '$1=="action" {print $2; exit}')
case "$path:$action" in
    /cgi-bin/api:|/cgi-bin/api:status) ;;
    /cgi-bin/admin:toggle-shield|/cgi-bin/admin:gpio-save|/cgi-bin/admin:vlan-add|/cgi-bin/admin:vlan-remove)
        plain '503 Service Unavailable' 'This hardware feature is not configured'; exit;;
    /cgi-bin/admin:toggle-antitether|/cgi-bin/admin:toggle-antivpn)
        . "$OPENWIFI_LIB_DIR/firewall.sh"
        fw_ready || { plain '503 Service Unavailable' 'Guest network is not ready'; exit; }
        ;;
    /cgi-bin/api:*|/cgi-bin/capport:*|/cgi-bin/admin:grant|/cgi-bin/admin:kick)
        . "$OPENWIFI_LIB_DIR/firewall.sh"
        fw_ready || { plain '503 Service Unavailable' 'Guest network is not ready'; exit; }
        ;;
esac
fi

# Serialize the shared shell session store and keep CGI output private.
umask 077
exec 7>"$OPENWIFI_RUN_DIR/cgi.lock"
flock -x 7
scratch="$OPENWIFI_RUN_DIR/cgi.$$"
mkdir "$scratch"
trap 'rm -f "$scratch/reply" "$scratch/body"; rmdir "$scratch"' EXIT
if [ "$REQUEST_METHOD" = POST ]; then
    body_drained=1
    if [ "$CONTENT_LENGTH" -gt 4096 ] && [ -x "$OPENWIFI_LIB_DIR/uplink/busybox-armel" ]; then
        "$OPENWIFI_LIB_DIR/uplink/busybox-armel" head -c "$CONTENT_LENGTH" > "$scratch/body" 2>/dev/null
    else
        dd bs=1 count="$CONTENT_LENGTH" of="$scratch/body" 2>/dev/null
    fi
    [ "$(wc -c < "$scratch/body")" -eq "$CONTENT_LENGTH" ] || { plain '400 Bad Request' 'Truncated body'; exit; }
else
    : > "$scratch/body"
    CONTENT_LENGTH=0
fi
if ! /bin/sh "$handler" < "$scratch/body" > "$scratch/reply"; then
    plain '500 Internal Server Error' 'Application request failed'; exit
fi
exec 8<"$scratch/reply"
IFS= read -r first <&8 || { plain '500 Internal Server Error' 'Empty CGI response'; exit; }
first=${first%"$cr"}
case "$first" in 'Status: '[1-5][0-9][0-9]' '*) printf 'HTTP/1.1 %s\r\n' "${first#Status: }";; *) plain '500 Internal Server Error' 'Invalid CGI response'; exit;; esac
printf 'Connection: close\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n'
while IFS= read -r line <&8; do
    line=${line%"$cr"}
    [ -n "$line" ] || break
    case "$line" in 'Content-Type: '*|'Cache-Control: '*|'Location: '*) printf '%s\r\n' "$line";; esac
done
printf '\r\n'
cat <&8
