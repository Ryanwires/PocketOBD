// Car battery monitoring and deep sleep so the dongle doesn't drain a parked car.
#pragma once
#include <Arduino.h>

namespace power {

// Call first thing in setup(). After a timer wake with the engine off this goes
// straight back to sleep and never returns.
void begin();

float vbat();                    // filtered car battery voltage (V)
void loop(bool phoneConnected);  // call from loop()
void noteActivity();             // keeps the dongle awake (commands, OBD traffic)
[[noreturn]] void sleepNow(uint32_t seconds, bool wakeOnCan);
const char* wakeReason();

}  // namespace power
