#include "obd.h"
#include "can_bus.h"
#include "config.h"

namespace obd {

static const Protocol kProtocols[] = {
    {6, 500000, false, "ISO 15765-4 CAN (11 bit, 500 kbps)"},
    {7, 500000, true, "ISO 15765-4 CAN (29 bit, 500 kbps)"},
    {8, 250000, false, "ISO 15765-4 CAN (11 bit, 250 kbps)"},
    {9, 250000, true, "ISO 15765-4 CAN (29 bit, 250 kbps)"},
};

static State s_state = State::Idle;
static const Protocol* s_proto = nullptr;
static uint32_t s_ecus[MAX_ECUS];
static int s_ecuCount = 0;

// Scratch buffers (single-threaded use from loop()).
static Response s_work[MAX_ECUS];
static Response s_tmp[MAX_ECUS];

State state() { return s_state; }
const Protocol* protocol() { return s_proto; }
int ecuCount() { return s_ecuCount; }
uint32_t ecuId(int i) { return (i >= 0 && i < s_ecuCount) ? s_ecus[i] : 0; }

const char* stateName() {
  switch (s_state) {
    case State::Idle: return "idle";
    case State::Detecting: return "detecting";
    case State::Ready: return "ready";
    case State::NoVehicle: return "nocar";
  }
  return "idle";
}

void markUnresponsive() { s_state = State::NoVehicle; }

void formatEcu(uint32_t id, char* buf, size_t n) {
  if (id > 0x7FF) snprintf(buf, n, "%08lX", (unsigned long)id);
  else snprintf(buf, n, "%03lX", (unsigned long)id);
}

static bool isResponseId(const CanFrame& f) {
  if (!s_proto) return false;
  if (s_proto->ext) return f.ext && (f.id & 0x1FFFFF00UL) == 0x18DAF100UL;
  return !f.ext && f.id >= 0x7E8 && f.id <= 0x7EF;
}

static void sendFlowControl(uint32_t respId) {
  CanFrame fc;
  fc.ext = s_proto->ext;
  fc.len = 8;
  // 11 bit: physical request ID = response ID - 8. 29 bit: 18 DA <ecu> F1.
  fc.id = fc.ext ? (0x18DA00F1UL | ((respId & 0xFF) << 8)) : (respId - 8);
  fc.data[0] = 0x30;  // ContinueToSend
  fc.data[1] = 0x00;  // block size: send everything
  fc.data[2] = 0x00;  // STmin: as fast as you like
  for (int i = 3; i < 8; i++) fc.data[i] = OBD_PAD_BYTE;
  canbus::send(fc, 10);
}

struct Slot {
  bool used;
  bool done;
  bool multi;        // multi-frame transfer in progress
  uint32_t id;
  uint16_t expected;
  uint16_t got;
  uint8_t nextSeq;
};

int request(const uint8_t* req, uint8_t len, Response* out, int maxOut,
            uint32_t timeoutMs, bool stopAfterFirst) {
  if (!s_proto || !canbus::running()) return -1;
  if (len == 0 || len > 7) return -2;

  canbus::flushRx();

  CanFrame f;
  f.ext = s_proto->ext;
  f.id = f.ext ? 0x18DB33F1UL : 0x7DF;
  f.len = 8;
  f.data[0] = len;  // ISO-TP single frame
  memcpy(&f.data[1], req, len);
  for (int i = len + 1; i < 8; i++) f.data[i] = OBD_PAD_BYTE;
  if (!canbus::send(f, 20)) return -3;

  Slot slots[MAX_ECUS] = {};
  int nOut = 0;
  uint32_t deadline = millis() + timeoutMs;

  while ((int32_t)(deadline - millis()) > 0) {
    CanFrame r;
    if (!canbus::receive(r, 4)) continue;
    if (!isResponseId(r) || r.len < 1) continue;

    // Find (or allocate) the reassembly slot for this ECU.
    int si = -1;
    for (int i = 0; i < MAX_ECUS; i++)
      if (slots[i].used && slots[i].id == r.id) { si = i; break; }
    if (si < 0) {
      for (int i = 0; i < MAX_ECUS; i++)
        if (!slots[i].used) { si = i; slots[i] = {}; slots[i].used = true; slots[i].id = r.id; break; }
    }
    if (si < 0) continue;
    Slot& s = slots[si];
    Response& w = s_work[si];
    if (s.done) continue;

    bool complete = false;
    const uint8_t pci = r.data[0] >> 4;
    if (pci == 0x0) {  // single frame
      uint8_t l = r.data[0] & 0x0F;
      if (l == 0 || l > 7 || l > r.len - 1) continue;
      memcpy(w.data, &r.data[1], l);
      w.len = l;
      complete = true;
    } else if (pci == 0x1) {  // first frame
      if (r.len < 8) continue;
      uint16_t total = ((uint16_t)(r.data[0] & 0x0F) << 8) | r.data[1];
      if (total < 8) continue;
      s.expected = total > MAX_PAYLOAD ? MAX_PAYLOAD : total;
      memcpy(w.data, &r.data[2], 6);
      s.got = 6;
      s.nextSeq = 1;
      s.multi = true;
      sendFlowControl(r.id);
      deadline = millis() + 1000;  // N_Cr: wait up to 1 s for consecutive frames
    } else if (pci == 0x2) {  // consecutive frame
      if (!s.multi) continue;
      if ((r.data[0] & 0x0F) != s.nextSeq) { s.multi = false; s.used = false; continue; }
      uint16_t take = s.expected - s.got;
      if (take > 7) take = 7;
      if (take > r.len - 1) take = r.len - 1;
      memcpy(&w.data[s.got], &r.data[1], take);
      s.got += take;
      s.nextSeq = (s.nextSeq + 1) & 0x0F;
      if (s.got >= s.expected) {
        w.len = s.expected;
        s.multi = false;
        complete = true;
      } else {
        deadline = millis() + 1000;
      }
    } else {
      continue;  // flow control from an ECU or unknown PCI
    }

    if (!complete) continue;
    w.ecu = r.id;

    // 7F <sid> 78: "request received, response pending" -> keep waiting for the real answer.
    if (w.len >= 3 && w.data[0] == 0x7F && w.data[2] == 0x78) {
      s.got = 0;
      deadline = millis() + OBD_PENDING_MS;
      continue;
    }

    s.done = true;
    if (nOut < maxOut) {
      out[nOut].ecu = w.ecu;
      out[nOut].len = w.len;
      memcpy(out[nOut].data, w.data, w.len);
      nOut++;
    }
    if (stopAfterFirst) break;

    // Other ECUs answer within P2CAN (50 ms). Shorten the wait unless a transfer is still running.
    bool busy = false;
    for (int i = 0; i < MAX_ECUS; i++) busy |= slots[i].used && slots[i].multi;
    uint32_t settle = millis() + OBD_SETTLE_MS;
    if (!busy && (int32_t)(deadline - settle) > 0) deadline = settle;
  }
  return nOut;
}

static void recordEcus(const Response* resp, int n) {
  s_ecuCount = 0;
  for (int i = 0; i < n && s_ecuCount < MAX_ECUS; i++) {
    bool seen = false;
    for (int k = 0; k < s_ecuCount; k++) seen |= s_ecus[k] == resp[i].ecu;
    if (!seen) s_ecus[s_ecuCount++] = resp[i].ecu;
  }
  // Sort so the engine ECU (lowest ID, 7E8 / 18DAF110) comes first.
  for (int i = 1; i < s_ecuCount; i++)
    for (int k = i; k > 0 && s_ecus[k] < s_ecus[k - 1]; k--) {
      uint32_t t = s_ecus[k]; s_ecus[k] = s_ecus[k - 1]; s_ecus[k - 1] = t;
    }
}

static bool probe(const Protocol& p) {
  if (!canbus::begin(p.bitrate, p.ext ? canbus::Filter::Obd29 : canbus::Filter::Obd11))
    return false;
  s_proto = &p;
  const uint8_t q[2] = {0x01, 0x00};
  for (int attempt = 0; attempt < 2; attempt++) {
    int n = request(q, 2, s_tmp, MAX_ECUS, 300);
    int good = 0;
    for (int i = 0; i < n; i++)
      if (s_tmp[i].len >= 2 && s_tmp[i].data[0] == 0x41 && s_tmp[i].data[1] == 0x00) s_tmp[good++] = s_tmp[i];
    if (good > 0) {
      recordEcus(s_tmp, good);
      return true;
    }
  }
  canbus::end();
  s_proto = nullptr;
  return false;
}

// Auto-detect like an ELM327: try each CAN protocol with an 01 00 request, most common first
// (500 kbps 11-bit covers every US car since 2008). We don't sniff in listen-only mode
// because ESP-IDF documents that listen-only is unreliable on the ESP32-C5 on a live bus.
bool connect(uint8_t forceProtocol) {
  s_state = State::Detecting;
  s_proto = nullptr;
  s_ecuCount = 0;

  if (forceProtocol >= 6 && forceProtocol <= 9) {
    if (probe(kProtocols[forceProtocol - 6])) { s_state = State::Ready; return true; }
    s_state = State::NoVehicle;
    return false;
  }

  // Remember what worked last time so reconnects are quick.
  static int lastGood = 0;
  for (int k = 0; k < 4; k++) {
    const int i = (lastGood + k) % 4;
    if (probe(kProtocols[i])) {
      lastGood = i;
      s_state = State::Ready;
      return true;
    }
  }
  canbus::end();
  canbus::transceiverActive(false);
  s_state = State::NoVehicle;
  return false;
}

void disconnect() {
  canbus::end();
  canbus::transceiverActive(false);
  s_proto = nullptr;
  s_ecuCount = 0;
  s_state = State::Idle;
}

int supportedPids(uint8_t* out, int maxOut) {
  bool sup[256] = {};
  uint16_t base = 0;
  while (base <= 0xE0) {
    const uint8_t q[2] = {0x01, (uint8_t)base};
    int n = request(q, 2, s_tmp, MAX_ECUS, OBD_TIMEOUT_MS);
    bool more = false;
    for (int i = 0; i < n; i++) {
      const Response& r = s_tmp[i];
      if (r.len < 6 || r.data[0] != 0x41 || r.data[1] != base) continue;
      uint32_t bits = ((uint32_t)r.data[2] << 24) | ((uint32_t)r.data[3] << 16) |
                      ((uint32_t)r.data[4] << 8) | r.data[5];
      for (int b = 0; b < 32; b++)
        if (bits & (0x80000000UL >> b)) sup[base + 1 + b] = true;
      if (bits & 1) more = true;
    }
    if (!more) break;
    base += 0x20;
  }
  int count = 0;
  for (int pid = 1; pid < 256 && count < maxOut; pid++) {
    if (pid % 0x20 == 0) continue;  // "PIDs supported [xx-yy]" entries aren't data
    if (sup[pid]) out[count++] = (uint8_t)pid;
  }
  return count;
}

}  // namespace obd
