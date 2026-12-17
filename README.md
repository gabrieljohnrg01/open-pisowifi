<p align="center">
  <img src="docs/logo.jpg" alt="Open-PisoWiFi" width="240">
</p>

# OpenPisoWiFi

A 100% open-source, self-hosted Piso WiFi / captive-portal hotspot system built on **OpenWrt 24.10**, cleanly split into two independent editions sharing one core UI & engine:

```
open-pisowifi/
├── common/                          # Shared portal UI, admin panel, CGIs, firewall, shaping, agent & hardening
├── orangepi/                        # Orange Pi Edition (SD-card .img.gz + direct GPIO coin acceptor + USB-to-LAN)
├── routers/
│   └── ruijie-ew1200g-pro/          # Ruijie RG-EW1200G PRO v1.1 (.bin + ESP8266 coinbox)
├── test/simulator.mjs               # Local browser simulator (no hardware required)
└── .github/workflows/
    ├── build-orangepi.yml
    └── build-router-ruijie-ew1200g-pro.yml
```

## Choose Your Hardware
- **Orange Pi Edition:** See [orangepi/README.md](orangepi/README.md) — builds a microSD `.img.gz` for Orange Pi One / PC / Zero / Zero 2 / Zero 3 / PC 2 with direct GPIO coin-pulse & relay support.
- **Ruijie RG-EW1200G PRO v1.1:** See [routers/ruijie-ew1200g-pro/README.md](routers/ruijie-ew1200g-pro/README.md) — builds a `sysupgrade.bin` + ESP8266 NodeMCU coinbox `.bin`. Add future routers as separate folders under `routers/<model>/`.

## Local Browser Simulator (Test Without Hardware)
```bash
node test/simulator.mjs
```
- Customer Portal: `http://127.0.0.1:8080/`
- Admin Panel: `http://127.0.0.1:8080/admin` *(password: `admin`)*
- Virtual Coinbox: `http://127.0.0.1:8080/sim-coinbox.html`
