// OBD-II over CAN (ISO 15765-4) with ISO-TP (ISO 15765-2) reassembly.
#pragma once
#include <Arduino.h>

namespace obd {

constexpr int MAX_ECUS = 8;
constexpr int MAX_PAYLOAD = 256;

struct Response {
  uint32_t ecu = 0;   // CAN ID the answer came from (0x7E8.., or 0x18DAF1xx)
  uint16_t len = 0;
  uint8_t data[MAX_PAYLOAD];
};

struct Protocol {
  uint8_t number;     // ELM327-style protocol number (6..9)
  uint32_t bitrate;
  bool ext;           // 29-bit addressing
  const char* name;
};

enum class State : uint8_t { Idle, Detecting, Ready, NoVehicle };

// forceProtocol: 0 = auto detect, 6..9 = ELM327 protocol numbers.
bool connect(uint8_t forceProtocol = 0);
void disconnect();
State state();
const char* stateName();
void markUnresponsive();
const Protocol* protocol();

int ecuCount();
uint32_t ecuId(int i);
void formatEcu(uint32_t id, char* buf, size_t n);

// Sends a functional (broadcast) request and collects answers from every ECU.
// Returns the number of responses written to `out`, or a negative value on error.
// stopAfterFirst: return as soon as one ECU has answered (fast live-data polling).
int request(const uint8_t* req, uint8_t len, Response* out, int maxOut,
            uint32_t timeoutMs, bool stopAfterFirst = false);

// Mode 01 supported PIDs, merged across all ECUs. Returns count written to out.
int supportedPids(uint8_t* out, int maxOut);

}  // namespace obd
