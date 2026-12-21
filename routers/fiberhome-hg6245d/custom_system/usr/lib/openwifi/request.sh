#!/bin/sh
set -eu

app=$(cd "$(dirname "$0")" && pwd)
root=${OPENWIFI_ROOT:-$(cd "$app/../../.." && pwd)}
. "$app/store.sh"
cr=$(printf '\r')

response() {
    printf 'HTTP/1.1 %s\r\nContent-Type: %s\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n' "$1" "$2"
}

plain() {
    response "$1" 'text/plain; charset=UTF-8'
    printf '\r\n%s\n' "$2"
}

IFS=' ' read -r -n 1025 method path version || exit 0
version=${version%"$cr"}
case "$version" in HTTP/1.0|HTTP/1.1) ;; *) plain '400 Bad Request' 'Invalid request'; exit;; esac
length=
cookie=
authorization=
count=0
while IFS= read -r -n 2049 line; do
    line=${line%"$cr"}
    [ -z "$line" ] && break
    count=$((count + 1))
    if [ "$count" -gt 32 ] || [ "${#line}" -gt 2048 ]; then
        plain '431 Request Header Fields Too Large' 'Invalid headers'
        exit
    fi
    case "$line" in
        [Cc][Oo][Nn][Tt][Ee][Nn][Tt]-[Ll][Ee][Nn][Gg][Tt][Hh]:*)
            if [ -n "$length" ]; then plain '400 Bad Request' 'Duplicate length'; exit; fi
            length=$(printf '%s' "${line#*:}" | tr -d ' \t')
            ;;
        [Cc][Oo][Oo][Kk][Ii][Ee]:*) cookie=${line#*:} ;;
        [Aa][Uu][Tt][Hh][Oo][Rr][Ii][Zz][Aa][Tt][Ii][Oo][Nn]:*)
            if [ -n "$authorization" ]; then plain '400 Bad Request' 'Duplicate authorization'; exit; fi
            authorization=${line#*:}
            ;;
        [Tt][Rr][Aa][Nn][Ss][Ff][Ee][Rr]-[Ee][Nn][Cc][Oo][Dd][Ii][Nn][Gg]:*)
            plain '400 Bad Request' 'Unsupported transfer encoding'; exit;;
    esac
done

admin_required() {
    if [ -r "$state/admin.token" ] && IFS= read -r expected < "$state/admin.token" &&
        valid_code "$expected" && [ "$authorization" = " Bearer $expected" ]; then
        return 0
    fi
    plain '401 Unauthorized' 'Admin token required'
    exit
}

asset() {
    response '200 OK' "$2"
    printf '\r\n'
    cat "$root/www/openwifi/$1"
}

case "$method $path" in
    'GET /admin') asset admin.html 'text/html; charset=UTF-8' ;;
    'GET /assets/portal.css') asset assets/portal.css 'text/css; charset=UTF-8' ;;
    'GET /assets/logo.svg') asset assets/logo.svg 'image/svg+xml' ;;
    'GET /assets/prototype.js') asset assets/prototype.js 'text/javascript; charset=UTF-8' ;;
    'GET /assets/admin.js') asset assets/admin.js 'text/javascript; charset=UTF-8' ;;
    'GET /admin/status')
        admin_required
        open_store
        prune_sessions "$(clock_seconds)"
        vouchers=$(find "$state/vouchers" -type f | wc -l)
        sessions=$(find "$state/sessions" -type f | wc -l)
        response '200 OK' 'application/json'
        printf '\r\n{"vouchers":%d,"sessions":%d,"networkAccess":false}\n' "$vouchers" "$sessions"
        ;;
    'POST /admin/vouchers')
        admin_required
        case "$length" in 1|2|3) ;; *) plain '400 Bad Request' 'Expected minutes'; exit;; esac
        minutes=$(dd bs=1 count="$length" 2>/dev/null)
        case "$minutes" in ''|*[!0-9]*) plain '400 Bad Request' 'Expected minutes'; exit;; esac
        if [ "${#minutes}" -ne "$length" ] || [ "$minutes" -lt 1 ] || [ "$minutes" -gt 480 ]; then
            plain '400 Bad Request' 'Minutes must be 1 through 480'; exit
        fi
        if voucher=$("$app/voucher.sh" "$minutes"); then
            response '201 Created' 'application/json'
            printf '\r\n{"code":"%s"}\n' "$voucher"
        else
            plain '409 Conflict' 'Voucher could not be created'
        fi
        ;;
    'GET /')
        response '200 OK' 'text/html; charset=UTF-8'
        printf '\r\n'
        cat "$root/www/openwifi/index.html"
        ;;
    'GET /session')
        code=$(printf '%s' "$cookie" | sed -n 's/.*[ ;]openwifi_session=\([0-9a-f]*\).*/\1/p')
        open_store
        seconds=$(remaining "$code")
        response '200 OK' 'application/json'
        printf '\r\n{"seconds":%s,"networkAccess":false}\n' "$seconds"
        ;;
    'POST /redeem')
        if [ "$length" != 37 ]; then plain '400 Bad Request' 'Expected one voucher code'; exit; fi
        form=$(dd bs=1 count=37 2>/dev/null)
        case "$form" in code=*) code=${form#code=};; *) plain '400 Bad Request' 'Invalid code'; exit;; esac
        open_store
        if redeem_voucher "$code"; then
            response '303 See Other' 'text/plain; charset=UTF-8'
            printf 'Location: /\r\nSet-Cookie: openwifi_session=%s; Path=/; HttpOnly; SameSite=Strict\r\n\r\n' "$code"
        else
            plain '409 Conflict' 'Voucher is invalid or already used'
        fi
        ;;
    *) plain '404 Not Found' 'Route not found';;
esac

