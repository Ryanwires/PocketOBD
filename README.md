<p align="center">
  <img src="docs/images/app-icon.png" width="96" alt="PocketOBD icon">
</p>

<h1 align="center">PocketOBD</h1>

<p align="center">
  An open-source OBD-II dongle: a <b>Seeed Studio XIAO ESP32-C5</b> on a small PCB that plugs
  into your car, plus firmware and a SwiftUI app for iPhone and Apple-silicon Macs.
</p>

<p align="center">
  <img src="docs/images/pcb-top.png" width="460" alt="PocketOBD PCB">
  <img src="docs/images/app-dashboard.png" width="180" alt="Dashboard">
  <img src="docs/images/app-codes.png" width="180" alt="Trouble codes">
</p>

## Features

- **Live data:** RPM, speed, coolant, load, throttle, fuel level, temperatures, fuel trims,
  O2 sensors, instant fuel economy and about 80 more standard PIDs, with charts.
- **Trouble codes:** stored, pending and permanent, with descriptions and the freeze frame.
  Clearing is guarded: the dongle refuses while the engine runs.
- **Vehicle info:** VIN, ECU name, calibration ID, and emissions readiness monitors.
- **Battery voltage** at the OBD port.
- **Parks politely:** deep-sleeps when the car is off and wakes when you unlock or start it.
- **Secure:** Bluetooth LE with passkey pairing. Only read-only OBD services (plus
  clear-codes) get through to the car.
- **Demo mode** in the app, so you can try it without hardware.

Works with any car that speaks **OBD-II over CAN**: every US car from 2008, and most EU and
Asian cars from about 2006. K-line and J1850 cars aren't supported.

## Repository

| Folder | Contents |
|---|---|
| [`hardware/`](hardware) | KiCad 10 project, Gerbers, BOM, pick-and-place, Digi-Key cart, and the scripts that generate them |
| [`firmware/PocketOBD/`](firmware/PocketOBD) | Arduino sketch for the XIAO ESP32-C5 |
| [`ios/`](ios) | Xcode project for the iPhone / Mac app |
| [`docs/`](docs) | Images |

**Full documentation is in the [wiki](../../wiki):** how it works, parts and alternates,
ordering, assembly, firmware, the BLE protocol, and troubleshooting.

## Quick start

1. **Board:** upload [`hardware/fab/PocketOBD-gerbers.zip`](hardware/fab/PocketOBD-gerbers.zip)
   to any PCB maker (2 layers, 1.6 mm, 58 × 32 mm). For factory assembly, also upload the
   [BOM](hardware/fab/PocketOBD-BOM.csv) and [CPL](hardware/fab/PocketOBD-CPL.csv).
2. **Parts:** upload [`PocketOBD-DigiKey-5kits.csv`](hardware/fab/PocketOBD-DigiKey-5kits.csv)
   to Digi-Key, plus one OBD-II male pigtail cable per dongle.
3. **Firmware:** copy `firmware/PocketOBD/secrets.example.h` to `secrets.h` and set your
   passkey, then flash with the Arduino IDE (esp32 core 3.3.5+, board **XIAO_ESP32C5**).
4. **App:** add your Apple team to `ios/Config/Local.xcconfig`, open
   `ios/PocketOBD.xcodeproj`, and run on your iPhone or on **My Mac (Designed for iPhone)**.

## Hardware at a glance

```
OBD 16 (+12 V) ─ F1 fuse ─ D1 reverse protect ─ D2 TVS ─ U1 R-78K5.0-0.5 (5 V buck) ─┬─ U2 MCP2562
                                                                                   └─ D3 ─ XIAO 5V
OBD 6 / 14 (CAN H / L) ─ D4 ESD2CAN24 ─ U2 MCP2562 transceiver ─ XIAO D1 (RX) / D4 (TX) / D5 (STBY)
VBAT ─ 100k / 22k divider ─ XIAO D0 (ADC)
```

The KiCad design passes ERC and DRC (with schematic parity) with zero errors and zero
warnings. Everything in `hardware/` is regenerated from
[`hardware/scripts/design.py`](hardware/scripts/design.py) by `./hardware/build.sh`.

## Status

This is a first revision. The hardware design is checked by KiCad and the firmware and app
build cleanly, but it hasn't been tested on a real car yet. Issues and pull requests are welcome.

## License

PocketOBD is open source, and you're free to use, modify, share and sell it, as long as you
keep the credit.

| What | License |
|---|---|
| Firmware, app and scripts | [MIT](LICENSE) |
| Hardware design files (`hardware/`) | [CERN-OHL-P-2.0](hardware/LICENSE) |
| Documentation, images and the wiki | [CC BY 4.0](docs/LICENSE) |

**Don't use the app while driving.** Have a passenger do it, or pull over.
