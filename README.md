# OpenPisoWiFi

A 100% open-source, self-hosted Piso WiFi / captive-portal hotspot system built on **OpenWrt 24.10**, cleanly split into two independent editions sharing one core UI & engine:

```
open-pisowifi/
├── common/rootfs/       # Shared portal UI, admin panel, CGIs, firewall, shaping & agent
├── orangepi/            # Orange Pi Edition (SD-card .img.gz + direct GPIO coin acceptor + USB-to-LAN)
├── router/              # Router Edition (Ruijie RG-EW1200G PRO / OpenWrt .bin + ESP8266 NodeMCU coinbox)
├── test/simulator.mjs   # Local browser simulator (no hardware required)
└── .github/workflows/
    ├── build-orangepi.yml
    └── build-router.yml
```

## Choose Your Edition
- **Orange Pi Edition:** See [orangepi/README.md](orangepi/README.md) — builds a microSD `.img.gz` for Orange Pi One / PC / Zero / PC 2 with direct GPIO coin-pulse & relay support.
- **Router Edition:** See [router/README.md](router/README.md) — builds a `sysupgrade.bin` for Ruijie RG-EW1200G PRO v1.1 (or any OpenWrt 24.10 router) + ESP8266 NodeMCU coinbox `.bin`.

## Local Browser Simulator (Test Without Hardware)
```bash
node test/simulator.mjs
```
- Customer Portal: `http://127.0.0.1:8080/`
- Admin Panel: `http://127.0.0.1:8080/admin.html` *(password: `admin`)*
- Virtual Coinbox: `http://127.0.0.1:8080/sim-coinbox.html`
