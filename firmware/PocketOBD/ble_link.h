// BLE "serial" link to the phone: newline-delimited text commands in, JSON lines out.
#pragma once
#include <Arduino.h>

// Keep these in sync with ios/PocketOBD/BLE/BLETransport.swift
#define POBD_SERVICE_UUID "4F42D001-7C1A-4B8E-9E2D-5A6B7C8D9E0F"
#define POBD_RX_UUID      "4F42D002-7C1A-4B8E-9E2D-5A6B7C8D9E0F"  // phone -> dongle (write)
#define POBD_TX_UUID      "4F42D003-7C1A-4B8E-9E2D-5A6B7C8D9E0F"  // dongle -> phone (notify)

namespace ble {

void begin(const char* name);
bool connected();
void sendLine(const char* line);
bool popCommand(char* out, size_t n);

}  // namespace ble
