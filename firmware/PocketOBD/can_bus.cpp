#include "can_bus.h"
#include "config.h"
#include "esp_twai.h"
#include "esp_twai_onchip.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"

namespace canbus {

static twai_node_handle_t s_node = nullptr;
static QueueHandle_t s_rxQueue = nullptr;
static volatile bool s_busOff = false;

// The driver passes frames by pointer, so TX frames + buffers must outlive twai_node_transmit().
// A ring larger than the TX queue guarantees a slot is never reused while still queued.
static constexpr int TX_QUEUE_DEPTH = 8;
static constexpr int TX_RING = 16;
static twai_frame_t s_txFrames[TX_RING];
static uint8_t s_txData[TX_RING][8];
static int s_txHead = 0;

static bool IRAM_ATTR onRx(twai_node_handle_t handle, const twai_rx_done_event_data_t*, void*) {
  uint8_t buf[8];
  twai_frame_t rx = {};
  rx.buffer = buf;
  rx.buffer_len = sizeof(buf);
  if (twai_node_receive_from_isr(handle, &rx) != ESP_OK) return false;
  if (rx.header.rtr || rx.header.fdf) return false;

  CanFrame f;
  f.id = rx.header.id;
  f.ext = rx.header.ide;
  f.len = rx.header.dlc > 8 ? 8 : rx.header.dlc;
  memcpy(f.data, buf, f.len);

  BaseType_t woken = pdFALSE;
  xQueueSendFromISR(s_rxQueue, &f, &woken);
  return woken == pdTRUE;
}

static bool IRAM_ATTR onState(twai_node_handle_t, const twai_state_change_event_data_t* e, void*) {
  if (e->new_sta == TWAI_ERROR_BUS_OFF) s_busOff = true;
  return false;
}

void transceiverActive(bool on) {
  if (on) {
    pinMode(PIN_CAN_STBY, OUTPUT);
    digitalWrite(PIN_CAN_STBY, LOW);
    delayMicroseconds(50);  // MCP2562 / TJA1042 standby -> normal takes < 50 us
  } else {
    pinMode(PIN_CAN_STBY, INPUT);  // 10k pull-up on the board puts it in standby
  }
}

bool begin(uint32_t bitrate, Filter filter) {
  end();
  if (!s_rxQueue) s_rxQueue = xQueueCreate(64, sizeof(CanFrame));
  transceiverActive(true);

  twai_onchip_node_config_t cfg = {};
  cfg.io_cfg.tx = (gpio_num_t)PIN_CAN_TX;
  cfg.io_cfg.rx = (gpio_num_t)PIN_CAN_RX;
  cfg.io_cfg.quanta_clk_out = GPIO_NUM_NC;
  cfg.io_cfg.bus_off_indicator = GPIO_NUM_NC;
  cfg.bit_timing.bitrate = bitrate;
  cfg.fail_retry_cnt = 5;  // don't spam a bus we may have the wrong bitrate for
  cfg.tx_queue_depth = TX_QUEUE_DEPTH;
  cfg.intr_priority = 0;
  cfg.flags.no_receive_rtr = 1;

  if (twai_new_node_onchip(&cfg, &s_node) != ESP_OK) {
    s_node = nullptr;
    return false;
  }

  // Hardware filter: only OBD response IDs. (The software checks IDs again anyway.)
  twai_mask_filter_config_t mf = {};
  if (filter == Filter::Obd11) {
    mf.id = 0x7E8;
    mf.mask = 0x7F8;  // 1 = must match
    mf.is_ext = false;
  } else {
    mf.id = 0x18DAF100;
    mf.mask = 0x1FFFFF00;
    mf.is_ext = true;
  }
  twai_node_config_mask_filter(s_node, 0, &mf);
  twai_mask_filter_config_t off = {};
  off.id = 0xFFFFFFFF;  // id = mask = all ones -> filter accepts nothing
  off.mask = 0xFFFFFFFF;
  for (uint8_t i = 1; i < SOC_TWAI_MASK_FILTER_NUM; i++) twai_node_config_mask_filter(s_node, i, &off);

  twai_event_callbacks_t cbs = {};
  cbs.on_rx_done = onRx;
  cbs.on_state_change = onState;
  if (twai_node_register_event_callbacks(s_node, &cbs, nullptr) != ESP_OK ||
      twai_node_enable(s_node) != ESP_OK) {
    twai_node_delete(s_node);
    s_node = nullptr;
    return false;
  }
  s_busOff = false;
  xQueueReset(s_rxQueue);
  return true;
}

void end() {
  if (!s_node) return;
  twai_node_disable(s_node);
  twai_node_delete(s_node);
  s_node = nullptr;
}

bool running() { return s_node != nullptr; }

bool send(const CanFrame& f, uint32_t timeoutMs) {
  if (!s_node) return false;
  const int slot = s_txHead;
  s_txHead = (s_txHead + 1) % TX_RING;

  twai_frame_t& tx = s_txFrames[slot];
  tx = {};
  const uint8_t len = f.len > 8 ? 8 : f.len;
  memcpy(s_txData[slot], f.data, len);
  tx.header.id = f.id;
  tx.header.ide = f.ext ? 1 : 0;
  tx.header.dlc = len;
  tx.buffer = s_txData[slot];
  tx.buffer_len = len;
  return twai_node_transmit(s_node, &tx, (int)timeoutMs) == ESP_OK;
}

bool receive(CanFrame& f, uint32_t timeoutMs) {
  if (!s_node || !s_rxQueue) return false;
  return xQueueReceive(s_rxQueue, &f, pdMS_TO_TICKS(timeoutMs)) == pdTRUE;
}

void flushRx() {
  if (s_rxQueue) xQueueReset(s_rxQueue);
}

void service() {
  if (s_node && s_busOff) {
    s_busOff = false;
    twai_node_recover(s_node);  // rejoins after 128 x 11 recessive bits
  }
}

}  // namespace canbus
