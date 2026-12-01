// PocketOBD firmware configuration
// Target: Seeed Studio XIAO ESP32-C5 (Arduino core esp32 >= 3.3.5, board "XIAO_ESP32C5")
#pragma once
#include <Arduino.h>

#define FW_VERSION  "1.0.0"
#define DEVICE_NAME "PocketOBD"

// ---------------------------------------------------------------------------
// BLE security
// The phone has to enter a 6-digit passkey the first time it pairs.
// Put YOUR passkey in secrets.h: copy secrets.example.h to secrets.h and edit it.
// secrets.h is git-ignored, so your passkey never ends up on GitHub.
// Set BLE_REQUIRE_PASSKEY to 0 to allow unauthenticated connections (bench testing only).
// ---------------------------------------------------------------------------
#define BLE_REQUIRE_PASSKEY 1
#if __has_include("secrets.h")
#include "secrets.h"
#endif
#ifndef BLE_PASSKEY
#define BLE_PASSKEY 123456
#warning "Using the default BLE passkey 123456. Copy secrets.example.h to secrets.h and pick your own."
#endif

// ---------------------------------------------------------------------------
// Pin map. Must match hardware/PocketOBD.kicad_sch
//
//   XIAO pad | ESP32-C5 | Function
//   D0       | GPIO1    | Car battery sense (100k / 22k divider), ADC + LP GPIO
//   D1       | GPIO0    | CAN RXD from transceiver (LP GPIO, so it can wake from deep sleep)
//   D4       | GPIO23   | CAN TXD to transceiver
//   D5       | GPIO24   | Transceiver STBY (HIGH = standby, 10k pull-up on the PCB)
//   LED      | GPIO27   | On-board user LED
// ---------------------------------------------------------------------------
constexpr int PIN_VBAT     = 1;
constexpr int PIN_CAN_RX   = 0;
constexpr int PIN_CAN_TX   = 23;
constexpr int PIN_CAN_STBY = 24;
constexpr int PIN_LED      = 27;
constexpr bool LED_ACTIVE_LOW = true;   // flip if the user LED is inverted on your board

// Battery sense divider: R1 = 100k (top), R2 = 22k (bottom). The divider sits after the
// reverse-polarity Schottky (D1), so add its forward drop back on.
constexpr float VBAT_DIVIDER    = (100.0f + 22.0f) / 22.0f;
constexpr float VBAT_DIODE_DROP = 0.30f;

// ---------------------------------------------------------------------------
// Power management (OBD pin 16 is always-on battery power)
// ---------------------------------------------------------------------------
#define ENABLE_AUTO_SLEEP 1
constexpr float    ENGINE_RUNNING_V       = 13.2f;   // alternator charging -> engine is running
constexpr float    LOW_BATTERY_V          = 11.8f;   // back off further below this
constexpr float    MIN_CAR_POWER_V        = 6.0f;    // below this we're on USB only: never sleep
constexpr uint32_t IDLE_BEFORE_SLEEP_MS   = 120000;  // no phone + engine off for this long -> sleep
constexpr uint32_t SLEEP_CHECK_INTERVAL_S = 30;      // timer wake to re-check battery voltage
constexpr uint32_t LOW_BATT_SLEEP_S       = 600;
constexpr uint8_t  MAX_CAN_WAKE_STREAK    = 3;       // stop waking on CAN if the bus keeps chattering

// ---------------------------------------------------------------------------
// OBD-II timing
// ---------------------------------------------------------------------------
constexpr uint32_t OBD_TIMEOUT_MS        = 200;   // wait for the first ECU to answer
constexpr uint32_t OBD_LONG_TIMEOUT_MS   = 600;   // DTC / VIN style requests
constexpr uint32_t OBD_SETTLE_MS         = 80;    // extra wait for other ECUs after a reply
constexpr uint32_t OBD_PENDING_MS        = 5000;  // ECU sent 7F xx 78 (response pending)
constexpr uint32_t OBD_RECONNECT_MS      = 5000;
constexpr uint8_t  OBD_PAD_BYTE          = 0x00;
constexpr int      MAX_WATCH_PIDS        = 24;
