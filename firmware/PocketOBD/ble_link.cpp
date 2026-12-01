#include "ble_link.h"
#include "config.h"

#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLESecurity.h>

namespace ble {

static constexpr size_t CMD_MAX = 160;
static constexpr size_t CHUNK = 180;  // iOS negotiates an ATT MTU >= 185

struct Cmd { char text[CMD_MAX]; };

static BLEServer* s_server = nullptr;
static BLECharacteristic* s_tx = nullptr;
static volatile bool s_connected = false;
static QueueHandle_t s_queue = nullptr;
static char s_partial[CMD_MAX];
static size_t s_partialLen = 0;

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer*) override { s_connected = true; }
  void onDisconnect(BLEServer*) override {
    s_connected = false;
    s_partialLen = 0;
  }
};

class RxCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic* c) override {
    String v = c->getValue();
    for (size_t i = 0; i < v.length(); i++) {
      char ch = v[i];
      if (ch == '\n' || ch == '\r') {
        if (s_partialLen > 0) {
          Cmd cmd;
          memcpy(cmd.text, s_partial, s_partialLen);
          cmd.text[s_partialLen] = 0;
          xQueueSend(s_queue, &cmd, 0);
          s_partialLen = 0;
        }
      } else if (s_partialLen < CMD_MAX - 1) {
        s_partial[s_partialLen++] = ch;
      }
    }
  }
};

void begin(const char* name) {
  s_queue = xQueueCreate(8, sizeof(Cmd));

  BLEDevice::init(name);
  BLEDevice::setMTU(247);

  uint32_t rxProps = BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR;

#if BLE_REQUIRE_PASSKEY
  // Passkey + MITM + LE Secure Connections. iOS shows a passkey prompt on first pairing.
  BLESecurity* sec = new BLESecurity();
  sec->setPassKey(true, BLE_PASSKEY);
  sec->setCapability(ESP_IO_CAP_OUT);
  sec->setAuthenticationMode(true, true, true);
  rxProps |= BLECharacteristic::PROPERTY_WRITE_AUTHEN;  // NimBLE: writes need an authenticated link
#endif

  s_server = BLEDevice::createServer();
  s_server->setCallbacks(new ServerCallbacks());
  s_server->advertiseOnDisconnect(true);

  BLEService* svc = s_server->createService(POBD_SERVICE_UUID);
  s_tx = svc->createCharacteristic(POBD_TX_UUID, BLECharacteristic::PROPERTY_NOTIFY);
  BLECharacteristic* rx = svc->createCharacteristic(POBD_RX_UUID, rxProps);
  rx->setCallbacks(new RxCallbacks());
  svc->start();

  BLEAdvertising* adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(POBD_SERVICE_UUID);
  adv->setScanResponse(true);
  adv->setMinPreferred(0x06);  // helps iOS connection parameter negotiation
  adv->setMaxPreferred(0x12);
  BLEDevice::startAdvertising();
}

bool connected() { return s_connected; }

void sendLine(const char* line) {
  if (!s_connected || !s_tx) return;
  static uint8_t chunk[CHUNK];
  const size_t len = strlen(line);
  const size_t total = len + 1;  // + '\n'
  size_t off = 0;
  while (off < total) {
    size_t n = total - off;
    if (n > CHUNK) n = CHUNK;
    for (size_t i = 0; i < n; i++) chunk[i] = (off + i < len) ? (uint8_t)line[off + i] : '\n';
    s_tx->setValue(chunk, n);
    s_tx->notify();
    off += n;
    if (off < total) delay(4);  // let the stack drain between chunks
  }
}

bool popCommand(char* out, size_t n) {
  if (!s_queue) return false;
  Cmd cmd;
  if (xQueueReceive(s_queue, &cmd, 0) != pdTRUE) return false;
  strncpy(out, cmd.text, n - 1);
  out[n - 1] = 0;
  return true;
}

}  // namespace ble
