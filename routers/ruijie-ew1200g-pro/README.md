# OpenPisoWiFi — Router Edition

Targets **Ruijie Reyee RG-EW1200G PRO v1.1 (`ramips/mt7621`)** and other OpenWrt 24.10 DSA routers, paired with a wireless **NodeMCU / ESP8266 coinbox** (`router/esp8266-coinbox/`).

## Build `.bin`
- **GitHub Actions:** Run **Build Router Edition (.bin)** to build both `sysupgrade.bin` (with `coinbox.bin` pre-baked for local OTA) and `openwifi-coinbox-esp8266.bin`.
- **Linux / WSL2:** `chmod +x router/build-router.sh && ./router/build-router.sh`

## NodeMCU Coinbox Pinout
- `D5` (`GPIO14`) = Coin Acceptor `COIN` pulse wire (`INPUT_PULLUP`, falling edge)
- `D6` (`GPIO12`) = 5V Relay controlling coin acceptor 12V power
- `GND` = Common ground
