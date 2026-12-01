#include "power.h"
#include "can_bus.h"
#include "config.h"
#include "esp_sleep.h"

namespace power {

RTC_DATA_ATTR static uint8_t s_canWakeStreak = 0;

static float s_vbat = 0;
static uint32_t s_lastActivity = 0;
static uint32_t s_lastSample = 0;
static const char* s_wake = "power-on";

static float measure() {
  uint32_t mv = 0;
  for (int i = 0; i < 8; i++) mv += analogReadMilliVolts(PIN_VBAT);
  float v = (mv / 8.0f) / 1000.0f * VBAT_DIVIDER;
  return v > 1.0f ? v + VBAT_DIODE_DROP : v;
}

static void ledOff() {
  pinMode(PIN_LED, OUTPUT);
  digitalWrite(PIN_LED, LED_ACTIVE_LOW ? HIGH : LOW);
}

void sleepNow(uint32_t seconds, bool wakeOnCan) {
  canbus::end();
  canbus::transceiverActive(false);  // STBY released -> pulled high -> transceiver standby
  pinMode(PIN_CAN_TX, INPUT);
  ledOff();

  esp_sleep_enable_timer_wakeup((uint64_t)seconds * 1000000ULL);
  if (wakeOnCan) {
    // In standby the transceiver pulls RXD low when it sees bus activity (door unlock, ignition on).
#if SOC_PM_SUPPORT_EXT1_WAKEUP
    esp_sleep_enable_ext1_wakeup_io(1ULL << PIN_CAN_RX, ESP_EXT1_WAKEUP_ANY_LOW);
#elif SOC_GPIO_SUPPORT_DEEPSLEEP_WAKEUP
    esp_deep_sleep_enable_gpio_wakeup(1ULL << PIN_CAN_RX, ESP_GPIO_WAKEUP_GPIO_LOW);
#endif
  }
  Serial.flush();
  esp_deep_sleep_start();
}

void begin() {
  analogReadResolution(12);
  analogSetPinAttenuation(PIN_VBAT, ADC_11db);
  canbus::transceiverActive(false);

  s_vbat = measure();
  const esp_sleep_wakeup_cause_t cause = esp_sleep_get_wakeup_cause();

  if (cause == ESP_SLEEP_WAKEUP_TIMER) {
    s_wake = "timer";
#if ENABLE_AUTO_SLEEP
    if (s_vbat > MIN_CAR_POWER_V && s_vbat < ENGINE_RUNNING_V) {
      // Quick check only: engine still off, go back to sleep without starting radios.
      const bool low = s_vbat < LOW_BATTERY_V;
      sleepNow(low ? LOW_BATT_SLEEP_S : SLEEP_CHECK_INTERVAL_S,
               !low && s_canWakeStreak < MAX_CAN_WAKE_STREAK);
    }
#endif
    s_canWakeStreak = 0;  // engine is running
  } else if (cause == ESP_SLEEP_WAKEUP_EXT1 || cause == ESP_SLEEP_WAKEUP_GPIO) {
    s_wake = "can";
    if (s_canWakeStreak < 255) s_canWakeStreak++;
  } else {
    s_canWakeStreak = 0;
  }
  s_lastActivity = millis();
}

float vbat() { return s_vbat; }
const char* wakeReason() { return s_wake; }
void noteActivity() { s_lastActivity = millis(); }

void loop(bool phoneConnected) {
  const uint32_t now = millis();
  if (now - s_lastSample >= 500) {
    s_lastSample = now;
    const float v = measure();
    s_vbat = (s_vbat < 1.0f) ? v : s_vbat * 0.8f + v * 0.2f;
  }

  if (phoneConnected) s_canWakeStreak = 0;
  if (phoneConnected || s_vbat >= ENGINE_RUNNING_V) s_lastActivity = now;

#if ENABLE_AUTO_SLEEP
  // Only sleep when we are actually powered from a car (not just USB on the bench).
  if (s_vbat > MIN_CAR_POWER_V && now - s_lastActivity > IDLE_BEFORE_SLEEP_MS) {
    const bool low = s_vbat < LOW_BATTERY_V;
    Serial.println("{\"t\":\"log\",\"msg\":\"idle, entering deep sleep\"}");
    sleepNow(low ? LOW_BATT_SLEEP_S : SLEEP_CHECK_INTERVAL_S,
             !low && s_canWakeStreak < MAX_CAN_WAKE_STREAK);
  }
#endif
}

}  // namespace power
