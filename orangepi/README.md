# OpenPisoWiFi — Orange Pi Edition

Targets **Orange Pi One, PC, Zero (`sunxi/cortexa7`)** and **Orange Pi PC 2 (`sunxi/cortexa53`)** running OpenWrt 24.10.5 from a microSD card with **direct GPIO coin-acceptor control** (`libgpiod`) and **USB-to-LAN WAN**.

## Build `.img.gz`
- **GitHub Actions:** Run **Build Orange Pi Edition (.img.gz)** and select your board.
- **Linux / WSL2:** `chmod +x orangepi/build-orangepi.sh && ./orangepi/build-orangepi.sh`

Flash the resulting `*sdcard.img.gz` to a microSD card using **BalenaEtcher** or **Raspberry Pi Imager**.

## Wiring
- **`eth0` (onboard Ethernet):** WAN DHCP → ISP modem/router (internet).
- **`eth1` (USB-to-LAN dongle):** LAN `10.0.0.1/24` → Wi-Fi AP (bridge mode) or switch.
- **GPIO (`gpiochip0`):** Pin 3 (`PA12` / Line `12`) = Coin Pulse (falling-edge), Pin 5 (`PA11` / Line `11`) = 5V Coin-Slot Power Relay, Pin 6/9 = GND.
