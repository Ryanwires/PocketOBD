// Thin wrapper around the ESP32-C5 TWAI (CAN) controller, using ESP-IDF's esp_twai driver.
#pragma once
#include <Arduino.h>

struct CanFrame {
  uint32_t id = 0;
  bool ext = false;     // 29-bit identifier
  uint8_t len = 0;
  uint8_t data[8] = {0};
};

namespace canbus {

enum class Filter {
  Obd11,  // only 0x7E8..0x7EF
  Obd29,  // only 0x18DAF1xx
};

bool begin(uint32_t bitrate, Filter filter);
void end();
bool running();

bool send(const CanFrame& f, uint32_t timeoutMs = 20);
bool receive(CanFrame& f, uint32_t timeoutMs);
void flushRx();

// Call regularly: recovers from bus-off.
void service();

// Puts the transceiver into normal mode (STBY low) or standby (STBY released, pulled high).
void transceiverActive(bool on);

}  // namespace canbus
