# OpenPisoWiFi — implementation slice 1

Target: the Brazilian FiberHome HG6245D / RP2725 firmware. This implementation is additive: it does not replace the vendor UI, web server, GPON stack, VLANs, DHCP, Wi-Fi or routing.

## Added now

- A standalone CGI API at `rootfs/www/openwifi/cgi-bin/api`.
- Health endpoint.
- Coin-slot state endpoint.
- Device heartbeat endpoint with a shared-secret check.
- Coin-payment endpoint with a shared-secret check, input bounds, local session creation and sales logging.
- Payment fails closed unless the native agent's WAN probe state is `1`.

## API contract

All POST requests use `Content-Type: application/x-www-form-urlencoded`. Device POSTs must include `X-OpenWiFi-Secret`.

- `GET /api/health`
- `GET /api/coin-slot/state?deviceId=main`
- `POST /api/heartbeat` fields: `deviceId`, `mac`
- `POST /api/coin-payment` fields: `deviceId`, `mac`, `ip`, `pesos`, `minutes`

The CGI script expects the web server to set `PATH_INFO`, `REQUEST_METHOD`, `QUERY_STRING`, `CONTENT_LENGTH`, and `HTTP_X_OPENWIFI_SECRET`, as standard CGI servers do. The route mapping is not yet verified for the proprietary FiberHome `webs` server.

## Install layout (candidate only)

Place the script in a CGI-enabled location and the existing POSIX store/platform libraries under:

- `/fhconf/data/openwifi/lib/native-store.sh`
- `/fhconf/data/openwifi/lib/fiberhome-platform.sh`
- Secret file: `/fhconf/data/openwifi/device.secret` (root-owned, mode 0600)
- Runtime: `/var/run/openwifi`

The persistent path and CGI mapping remain deployment gates and must be checked on the live router. Do not register the init script or flash this source tree.

## Important safety boundary

This first slice creates accounting/session records only. It does not yet block unauthenticated clients, configure captive DNS/HTTP redirects, shape bandwidth, or modify vendor firewall rules. The portal must not be advertised as production-ready until the API route, client bridge, WAN state, and enforcement adapter are verified.
