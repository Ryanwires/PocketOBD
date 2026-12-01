/*
  PocketOBD firmware: XIAO ESP32-C5 OBD-II (CAN) to BLE bridge.

  The phone sends newline-terminated text commands, the dongle answers with one JSON object
  per line. The same commands work over USB serial (115200) for bench testing.

    HELLO                  -> hello + status
    STATUS                 -> status (state, protocol, ECUs, battery voltage)
    CONNECT                -> (re)detect the vehicle's OBD-II protocol
    PROTO <0|6|7|8|9>      -> 0 = auto, 6..9 = force ELM327-style protocol number
    PIDS                   -> {"t":"sup","pids":[...]}  mode 01 PIDs the car supports
    WATCH <hex,hex,..> [ms]-> stream {"t":"live","d":{"0C":"1AF8",...}} every [ms] (default 250)
    STOP                   -> stop streaming
    REQ <hex>              -> raw OBD request, e.g. REQ 03, REQ 0902, REQ 020C00
                              {"t":"resp","q":"03","r":[{"e":"7E8","d":"4301..."}]}
    CLEAR                  -> clear trouble codes (mode 04). Refused while the engine runs.
    SLEEP                  -> deep sleep now
    RESET                  -> reboot
*/
#include "config.h"
#include "can_bus.h"
#include "obd.h"
#include "ble_link.h"
#include "power.h"

// ---------------------------------------------------------------------------
// Small JSON line builder (fixed buffer, no heap)
// ---------------------------------------------------------------------------
class Line {
 public:
  Line& reset() { len_ = 0; buf_[0] = 0; return *this; }
  Line& raw(const char* s) {
    while (*s && len_ < sizeof(buf_) - 1) buf_[len_++] = *s++;
    buf_[len_] = 0;
    return *this;
  }
  Line& fmt(const char* f, ...) {
    va_list ap;
    va_start(ap, f);
    int n = vsnprintf(buf_ + len_, sizeof(buf_) - len_, f, ap);
    va_end(ap);
    if (n > 0) len_ = min(len_ + (size_t)n, sizeof(buf_) - 1);
    return *this;
  }
  Line& hex(const uint8_t* d, size_t n) {
    static const char* H = "0123456789ABCDEF";
    for (size_t i = 0; i < n && len_ < sizeof(buf_) - 3; i++) {
      buf_[len_++] = H[d[i] >> 4];
      buf_[len_++] = H[d[i] & 0x0F];
    }
    buf_[len_] = 0;
    return *this;
  }
  const char* c_str() const { return buf_; }

 private:
  char buf_[2400];
  size_t len_ = 0;
};

static Line g_line;
static obd::Response g_resp[obd::MAX_ECUS];

static uint8_t g_forceProto = 0;
static uint8_t g_watch[MAX_WATCH_PIDS];
static uint8_t g_watchMiss[MAX_WATCH_PIDS];
static int g_watchCount = 0;
static uint32_t g_watchInterval = 250;
static uint32_t g_lastCycle = 0;
static uint8_t g_deadCycles = 0;
static uint32_t g_lastStatus = 0;
static uint32_t g_lastReconnect = 0;
static uint32_t g_ledUntil = 0;
static bool g_wasConnected = false;

static void emit(const char* line) {
  ble::sendLine(line);
  Serial.println(line);
}

static void emitError(const char* msg) {
  g_line.reset().raw("{\"t\":\"err\",\"msg\":\"").raw(msg).raw("\"}");
  emit(g_line.c_str());
}

static void led(bool on) { digitalWrite(PIN_LED, (on ^ LED_ACTIVE_LOW) ? HIGH : LOW); }
static void flashLed() { g_ledUntil = millis() + 30; }

static void sendStatus() {
  char ecu[12];
  const obd::Protocol* p = obd::protocol();
  g_line.reset()
      .raw("{\"t\":\"status\",\"st\":\"").raw(obd::stateName()).raw("\"")
      .fmt(",\"pn\":%d", p ? p->number : 0)
      .raw(",\"proto\":\"").raw(p ? p->name : "").raw("\"")
      .fmt(",\"vb\":%.2f", power::vbat())
      .raw(",\"wake\":\"").raw(power::wakeReason()).raw("\"")
      .raw(",\"ecus\":[");
  for (int i = 0; i < obd::ecuCount(); i++) {
    obd::formatEcu(obd::ecuId(i), ecu, sizeof ecu);
    g_line.raw(i ? ",\"" : "\"").raw(ecu).raw("\"");
  }
  g_line.raw("]}");
  emit(g_line.c_str());
  g_lastStatus = millis();
}

static void sendHello() {
  g_line.reset()
      .raw("{\"t\":\"hello\",\"name\":\"" DEVICE_NAME "\",\"fw\":\"" FW_VERSION "\",\"hw\":\"XIAO-ESP32C5\"}");
  emit(g_line.c_str());
}

static bool doConnect() {
  g_line.reset().raw("{\"t\":\"status\",\"st\":\"detecting\"}");
  emit(g_line.c_str());
  bool ok = obd::connect(g_forceProto);
  g_deadCycles = 0;
  g_lastReconnect = millis();
  sendStatus();
  return ok;
}

static bool ensureConnected() {
  if (obd::state() == obd::State::Ready) return true;
  if (doConnect()) return true;
  emitError("No OBD-II response. Is the ignition on?");
  return false;
}

static int parseHex(const char* s, uint8_t* out, int maxOut) {
  int n = 0;
  int nib = -1;
  for (; *s && n < maxOut; s++) {
    char c = *s;
    int v;
    if (c >= '0' && c <= '9') v = c - '0';
    else if (c >= 'A' && c <= 'F') v = c - 'A' + 10;
    else if (c >= 'a' && c <= 'f') v = c - 'a' + 10;
    else continue;  // ignore spaces
    if (nib < 0) nib = v;
    else { out[n++] = (uint8_t)((nib << 4) | v); nib = -1; }
  }
  return nib >= 0 ? -1 : n;
}

static void sendResponses(const uint8_t* q, int qlen, int n) {
  char ecu[12];
  g_line.reset().raw("{\"t\":\"resp\",\"q\":\"").hex(q, qlen).raw("\",\"r\":[");
  for (int i = 0; i < n; i++) {
    obd::formatEcu(g_resp[i].ecu, ecu, sizeof ecu);
    g_line.raw(i ? "," : "").raw("{\"e\":\"").raw(ecu).raw("\",\"d\":\"").hex(g_resp[i].data, g_resp[i].len).raw("\"}");
  }
  g_line.raw("]}");
  emit(g_line.c_str());
}

// Only standard OBD-II diagnostic services. Mode 08 (on-board actuator tests) and all
// manufacturer / UDS services are blocked so a stray command can't poke at the car.
static bool allowedService(uint8_t sid) {
  return (sid >= 0x01 && sid <= 0x0A) && sid != 0x08;
}

static bool engineRunning() {
  const uint8_t q[2] = {0x01, 0x0C};
  int n = obd::request(q, 2, g_resp, obd::MAX_ECUS, OBD_TIMEOUT_MS, true);
  for (int i = 0; i < n; i++)
    if (g_resp[i].len >= 4 && g_resp[i].data[0] == 0x41 && g_resp[i].data[1] == 0x0C)
      return ((g_resp[i].data[2] << 8) | g_resp[i].data[3]) / 4 > 0;
  return false;
}

static void doRequest(const uint8_t* q, int qlen) {
  if (!allowedService(q[0])) { emitError("Only OBD-II services 01-07, 09, 0A are allowed"); return; }
  if (!ensureConnected()) return;
  if (q[0] == 0x04 && engineRunning()) {
    emitError("Turn the engine off (ignition on) before clearing codes");
    return;
  }
  uint32_t timeout = (q[0] == 0x01) ? OBD_TIMEOUT_MS : OBD_LONG_TIMEOUT_MS;
  int n = obd::request(q, (uint8_t)qlen, g_resp, obd::MAX_ECUS, timeout);
  if (n < 0) { emitError("CAN transmit failed"); return; }
  flashLed();
  sendResponses(q, qlen, n);
}

static void handleCommand(char* line) {
  power::noteActivity();
  // Upper-case and trim.
  for (char* p = line; *p; p++) *p = toupper((unsigned char)*p);
  while (*line == ' ') line++;
  char* end = line + strlen(line);
  while (end > line && (end[-1] == ' ' || end[-1] == '\r')) *--end = 0;
  if (!*line) return;

  char* arg = strchr(line, ' ');
  if (arg) { *arg++ = 0; while (*arg == ' ') arg++; }

  if (!strcmp(line, "HELLO")) {
    sendHello();
    sendStatus();
  } else if (!strcmp(line, "STATUS")) {
    sendStatus();
  } else if (!strcmp(line, "CONNECT")) {
    doConnect();
  } else if (!strcmp(line, "PROTO")) {
    int p = arg ? atoi(arg) : 0;
    g_forceProto = (p >= 6 && p <= 9) ? p : 0;
    doConnect();
  } else if (!strcmp(line, "PIDS")) {
    if (!ensureConnected()) return;
    uint8_t pids[224];
    int n = obd::supportedPids(pids, sizeof pids);
    g_line.reset().raw("{\"t\":\"sup\",\"pids\":[");
    for (int i = 0; i < n; i++) g_line.fmt(i ? ",%d" : "%d", pids[i]);
    g_line.raw("]}");
    emit(g_line.c_str());
  } else if (!strcmp(line, "WATCH")) {
    g_watchCount = 0;
    if (arg) {
      char* interval = strchr(arg, ' ');
      if (interval) { *interval++ = 0; g_watchInterval = constrain(atoi(interval), 50, 10000); }
      for (char* tok = strtok(arg, ","); tok && g_watchCount < MAX_WATCH_PIDS; tok = strtok(nullptr, ",")) {
        uint8_t pid;
        if (parseHex(tok, &pid, 1) == 1) {
          g_watch[g_watchCount] = pid;
          g_watchMiss[g_watchCount] = 0;
          g_watchCount++;
        }
      }
    }
    g_lastCycle = 0;
    if (g_watchCount) ensureConnected();
  } else if (!strcmp(line, "STOP")) {
    g_watchCount = 0;
  } else if (!strcmp(line, "REQ")) {
    uint8_t q[7];
    int n = arg ? parseHex(arg, q, sizeof q) : 0;
    if (n <= 0) { emitError("REQ needs 1-7 hex bytes"); return; }
    doRequest(q, n);
  } else if (!strcmp(line, "CLEAR")) {
    const uint8_t q[1] = {0x04};
    doRequest(q, 1);
  } else if (!strcmp(line, "SLEEP")) {
    power::sleepNow(SLEEP_CHECK_INTERVAL_S, true);
  } else if (!strcmp(line, "RESET")) {
    ESP.restart();
  } else {
    emitError("Unknown command");
  }
}

static void dropWatch(int i) {
  char msg[40];
  snprintf(msg, sizeof msg, "{\"t\":\"drop\",\"p\":\"%02X\"}", g_watch[i]);
  emit(msg);
  for (int k = i; k < g_watchCount - 1; k++) {
    g_watch[k] = g_watch[k + 1];
    g_watchMiss[k] = g_watchMiss[k + 1];
  }
  g_watchCount--;
}

// One pass over the watch list; results go out as a single "live" line.
static void pollCycle() {
  bool hit[MAX_WATCH_PIDS] = {};
  int hits = 0;
  g_line.reset().fmt("{\"t\":\"live\",\"ms\":%lu,\"d\":{", (unsigned long)millis());
  for (int i = 0; i < g_watchCount; i++) {
    const uint8_t q[2] = {0x01, g_watch[i]};
    int n = obd::request(q, 2, g_resp, obd::MAX_ECUS, OBD_TIMEOUT_MS, true);
    for (int k = 0; k < n; k++) {
      const obd::Response& r = g_resp[k];
      if (r.len >= 2 && r.data[0] == 0x41 && r.data[1] == g_watch[i]) {
        g_line.fmt(hits ? ",\"%02X\":\"" : "\"%02X\":\"", g_watch[i]).hex(r.data + 2, r.len - 2).raw("\"");
        hit[i] = true;
        hits++;
        break;
      }
    }
  }
  g_line.raw("}}");

  if (hits == 0) {
    // Nothing answered at all: the car probably switched off. Don't blame individual PIDs.
    if (++g_deadCycles >= 5) {
      obd::markUnresponsive();
      sendStatus();
    }
    return;
  }
  g_deadCycles = 0;
  flashLed();
  power::noteActivity();
  emit(g_line.c_str());

  // A PID that never answers while others do isn't supported: stop asking for it.
  for (int i = g_watchCount - 1; i >= 0; i--) {
    if (hit[i]) g_watchMiss[i] = 0;
    else if (++g_watchMiss[i] >= 3) dropWatch(i);
  }
}

static void readSerial() {
  static char buf[160];
  static size_t len = 0;
  while (Serial.available()) {
    char c = Serial.read();
    if (c == '\n' || c == '\r') {
      if (len) { buf[len] = 0; handleCommand(buf); len = 0; }
    } else if (len < sizeof buf - 1) {
      buf[len++] = c;
    }
  }
}

void setup() {
  power::begin();  // may go straight back to sleep after a timer wake
  Serial.begin(115200);
  pinMode(PIN_LED, OUTPUT);
  led(false);

  ble::begin(DEVICE_NAME);
  sendHello();
}

void loop() {
  char cmd[160];
  while (ble::popCommand(cmd, sizeof cmd)) handleCommand(cmd);
  readSerial();

  const bool phone = ble::connected();
  if (phone && !g_wasConnected) power::noteActivity();
  if (!phone && g_wasConnected) g_watchCount = 0;  // phone left: stop polling the car
  g_wasConnected = phone;

  const uint32_t now = millis();
  if (g_watchCount > 0) {
    if (obd::state() == obd::State::Ready) {
      if (now - g_lastCycle >= g_watchInterval) {
        g_lastCycle = now;
        pollCycle();
      }
    } else if (now - g_lastReconnect >= OBD_RECONNECT_MS) {
      doConnect();
    }
  }

  if (phone && now - g_lastStatus >= 2000) sendStatus();

  canbus::service();
  power::loop(phone);

  // LED: solid while a phone is connected, blinks on OBD traffic, slow heartbeat otherwise.
  bool on = phone ? (now >= g_ledUntil) : (now < g_ledUntil || (now % 3000) < 40);
  led(on);
  delay(2);
}
