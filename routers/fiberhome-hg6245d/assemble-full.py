"""Assemble the shared OpenPisoWiFi application for the RP2725 compatibility service."""
from pathlib import Path
import json
import re
import shutil

HERE = Path(__file__).resolve().parent
COMMON = HERE.parents[1] / "common/rootfs"
TARGET = HERE / "custom_system/full"
COMPAT = HERE / "compat"


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode("utf-8"))


def adapt(path):
    text = path.read_text(encoding="utf-8")
    text = re.sub(r"(?m)^\. /usr/lib/openwifi/([^\n]+)$", r'. "$OPENWIFI_LIB_DIR/\1"', text)
    text = text.replace("/etc/openwifi/", "${OPENWIFI_DIR}/")
    text = text.replace('OPENWIFI_DIR="/etc/openwifi"', 'OPENWIFI_DIR="${OPENWIFI_DIR:-/etc/openwifi}"')
    text = text.replace('RUN_DIR="/var/run/openwifi"', 'RUN_DIR="${OPENWIFI_RUN_DIR:-/var/run/openwifi}"')
    text = text.replace('mkdir -p /etc/openwifi', 'mkdir -p "$OPENWIFI_DIR"')
    return text


def main():
    lib = TARGET / "usr/lib/openwifi"
    web = TARGET / "www"
    config = TARGET / "etc/openwifi"
    for directory in (lib / "bin", web / "cgi-bin", config, TARGET / "etc/init.d"):
        directory.mkdir(parents=True, exist_ok=True)
    for name in ("index.html", "assets", "admin"):
        source = COMMON / "www" / name
        if source.is_dir():
            shutil.copytree(source, web / name, dirs_exist_ok=True)
        else:
            shutil.copyfile(source, web / name)
    for page in (web / "index.html", web / "admin/index.html"):
        html = page.read_text(encoding="utf-8")
        start = html.index("<main")
        end = html.index(">", start) + 1
        html = html[:end] + '\n<p id="rp2725Bandwidth" role="status" hidden>Bandwidth control is unavailable on this firmware.</p>' + html[end:]
        write(page, html)
    admin_js = web / "assets/admin.js"
    text = admin_js.read_text(encoding="utf-8").replace("const d = await adminApi('overview');", "const d = await adminApi('overview');\n      $('rp2725Bandwidth').hidden = d.bandwidth_enforced !== false;")
    write(admin_js, text)
    portal_js = web / "assets/portal.js"
    text = portal_js.read_text(encoding="utf-8").replace("function renderStatus(d) {", "function renderStatus(d) {\n    document.getElementById('rp2725Bandwidth').hidden = d.bandwidth_enforced !== false;")
    write(portal_js, text)
    for name in ("api", "admin", "capport"):
        text = adapt(COMMON / "www/cgi-bin" / name)
        if name in ("api", "admin"):
            from session_adapt import adapt_session_cgi
            text = adapt_session_cgi(name, text)
        if name == "capport":
            text = text.replace('store_init\n', '. "$OPENWIFI_LIB_DIR/firewall.sh"\nstore_init\n', 1)
            text = text.replace('if [ "$_rem" -gt 0 ]; then', 'if [ "$_rem" -gt 0 ] && fw_ready && [ -r "$(fw_auth_file "$CLIENT_MAC")" ] && grep -qxF "$REMOTE_ADDR" "$(fw_auth_file "$CLIENT_MAC")"; then')
        write(web / "cgi-bin" / f"{name}.sh", text)
    write(web / "cgi-bin/coinbox.sh", adapt(COMMON / "www/coinbox/cgi-bin/coinbox"))
    for name in ("store.sh", "license.sh"):
        write(lib / name, adapt(COMMON / "usr/lib/openwifi" / name))
    shutil.copyfile(COMPAT / "firewall.sh", lib / "firewall.sh")
    shutil.copyfile(COMPAT / "session-worker.sh", lib / "session-worker.sh")
    shutil.copyfile(COMPAT / "shaping.sh", lib / "shaping.sh")
    shutil.copyfile(COMPAT / "wifi.sh", lib / "wifi.sh")
    write(lib / "watchdog.sh", '#!/bin/sh\nshield_apply() { return 1; }\n')
    write(lib / "vlan.sh", '#!/bin/sh\nvlan_add() { return 1; }\nvlan_remove() { return 1; }\n')
    shutil.copyfile(COMPAT / "jsonfilter", lib / "bin/jsonfilter")
    shutil.copyfile(COMPAT / "jsonfilter.awk", lib / "bin/jsonfilter.awk")
    shutil.copyfile(COMPAT / "migrate-config.sh", lib / "migrate-config.sh")
    shutil.copyfile(COMPAT / "config.previous-default.json", config / "config.previous-default.json")
    shutil.copyfile(COMPAT / "curl", lib / "bin/curl")
    if (COMPAT / "usign").is_file():
        shutil.copyfile(COMPAT / "usign", lib / "bin/usign")
    ca_bundle = Path(r"C:\Program Files\Git\etc\pki\ca-trust\extracted\pem\tls-ca-bundle.pem")
    if ca_bundle.is_file():
        shutil.copyfile(ca_bundle, config / "ca-bundle.pem")
    elif not (config / "ca-bundle.pem").is_file():
        raise FileNotFoundError("TLS CA bundle required")
    shutil.copyfile(COMPAT / "listener-armv7", lib / "listener-armv7")
    request = (COMPAT / "full-request.sh").read_text(encoding="utf-8")
    request = request.replace('handler="$root/www$path"', 'handler="$root/www$path.sh"')
    write(lib / "request.sh", request)
    shutil.copyfile(COMPAT / "full-start.sh", TARGET / "start.sh")
    if (COMPAT / "busybox-armel").is_file():
        uplink = lib / "uplink"
        uplink.mkdir(exist_ok=True)
        for name in ("busybox-armel", "uplink.sh", "uplink-event.sh", "ipv4-lease.awk", "guest-policy.sh"):
            shutil.copyfile(COMPAT / name, uplink / name)
        shutil.copyfile(COMPAT / "full-uplink.sh", TARGET / "uplink.sh")
        write(config / "uplink.conf", '# Deployment profile. LAN1=WAN, LAN2-4 + Wi-Fi=Piso WiFi (10.0.0.1).\nOPENWIFI_UPLINK_PORT=lan1\nOPENWIFI_GUEST_MEMBERS="wl0 wl1 eth1.0 eth2.0 eth3.0"\n')
    agent = (HERE / "custom_system/etc/init.d/openwifi-agent").read_text(encoding="utf-8")
    agent = agent.replace('pidfile=$OPENWIFI_STATE/listener.pid', 'pidfile=${OPENWIFI_PID_FILE:-$OPENWIFI_STATE/listener.pid}')
    agent = agent.replace('"$OPENWIFI_STATE/start.lock"', '"${OPENWIFI_START_LOCK:-$OPENWIFI_STATE/start.lock}"')
    write(TARGET / "etc/init.d/openwifi-agent", agent)
    shutil.copyfile(COMPAT / "network.sh", TARGET / "network.sh")
    shutil.copyfile(HERE / "custom_system/etc/openwifi/listen.conf", config / "listen.conf")
    shutil.copyfile(COMMON / "etc/openwifi/license.pub", config / "license.pub")
    write(config / "platform", "fiberhome-hg6245d\n")
    bootstrap = (COMMON / "etc/uci-defaults/50-openwifi-bootstrap").read_text(encoding="utf-8")
    default = json.loads(bootstrap.split('cat > /etc/openwifi/config.json <<EOF\n', 1)[1].split('\nEOF', 1)[0])
    default.update(admin_password="admin", operator_password="operator", coinbox_secret="openwifi-local-key", anti_tether=False, anti_vpn=False)
    write(config / "config.default.json", json.dumps(default, indent=2)+"\n")
    print(f"Assembled {TARGET}")


if __name__ == "__main__":
    main()
