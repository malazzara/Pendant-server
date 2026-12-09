// lcd_dma.cpp: see lcd_dma.h.
#include "lcd_dma.h"
#include <Arduino.h>
#include <driver/spi_master.h>
#include <soc/gpio_reg.h>

#define LCD_DMA_HOST SPI2_HOST        // the bus Arduino_ESP32QSPI sets up
#define LCD_DMA_CHUNK 16384           // bytes per transaction: the bus allows (1024 * 16) + 8
#define LCD_DMA_SLOTS 4               // enough for a 32-line buffer (29.8 KB = 2 chunks)

static spi_device_handle_t dev = nullptr;
static spi_transaction_ext_t slot[LCD_DMA_SLOTS];
static int inFlight = 0;
static int cs = -1;
static LcdDmaDoneCb doneCb = nullptr;
static void *doneArg = nullptr;

static inline void csHigh() {
  if (cs < 32) REG_WRITE(GPIO_OUT_W1TS_REG, 1UL << cs);
  else REG_WRITE(GPIO_OUT1_W1TS_REG, 1UL << (cs - 32));
}
static inline void csLow() {
  if (cs < 32) REG_WRITE(GPIO_OUT_W1TC_REG, 1UL << cs);
  else REG_WRITE(GPIO_OUT1_W1TC_REG, 1UL << (cs - 32));
}

// Runs in the SPI interrupt after each transaction; the last one of a frame part ends it.
static void IRAM_ATTR postCb(spi_transaction_t *t) {
  if ((uintptr_t)t->user == 1) {
    csHigh();
    if (doneCb) doneCb(doneArg);
  }
}

bool lcdDmaBegin(int csPin, int hz, LcdDmaDoneCb done, void *arg) {
  cs = csPin;
  doneCb = done;
  doneArg = arg;
  spi_device_interface_config_t cfg = {};
  cfg.command_bits = 8;
  cfg.address_bits = 24;
  cfg.mode = 0;
  cfg.clock_source = SPI_CLK_SRC_DEFAULT;
  cfg.clock_speed_hz = hz;
  cfg.spics_io_num = -1;              // chip select is driven by hand, like the library does
  cfg.flags = SPI_DEVICE_HALFDUPLEX;
  cfg.queue_size = LCD_DMA_SLOTS;
  cfg.post_cb = postCb;
  if (spi_bus_add_device(LCD_DMA_HOST, &cfg, &dev) != ESP_OK) { dev = nullptr; return false; }
  return true;
}

void lcdDmaWait() {
  while (inFlight > 0) {
    spi_transaction_t *done;
    if (spi_device_get_trans_result(dev, &done, pdMS_TO_TICKS(200)) != ESP_OK) {   // should never happen
      inFlight = 0;
      csHigh();
      break;
    }
    inFlight--;
  }
}

void lcdDmaSend(uint16_t *px, uint32_t count) {
  lcdDmaWait();   // collect the previous part's results (it has finished already)

  // LVGL draws little-endian RGB565; the panel wants the high byte first.
  uint32_t *w = (uint32_t *)px;
  for (uint32_t i = 0, n = count / 2; i < n; i++) {
    uint32_t v = w[i];
    w[i] = ((v & 0x00FF00FFu) << 8) | ((v >> 8) & 0x00FF00FFu);
  }
  if (count & 1) px[count - 1] = (uint16_t)((px[count - 1] << 8) | (px[count - 1] >> 8));

  uint8_t *p = (uint8_t *)px;
  uint32_t left = count * 2;
  int n = 0;
  csLow();
  while (left && n < LCD_DMA_SLOTS) {
    uint32_t len = left > LCD_DMA_CHUNK ? LCD_DMA_CHUNK : left;
    spi_transaction_ext_t &t = slot[n];
    memset(&t, 0, sizeof(t));
    if (n == 0) {   // "write pixels, continue" (the window and RAMWR were sent just before)
      t.base.flags = SPI_TRANS_MODE_QIO;
      t.base.cmd = 0x32;
      t.base.addr = 0x003C00;
    } else {        // more of the same stream: no command or address phase
      t.base.flags = SPI_TRANS_MODE_QIO | SPI_TRANS_VARIABLE_CMD | SPI_TRANS_VARIABLE_ADDR | SPI_TRANS_VARIABLE_DUMMY;
    }
    t.base.tx_buffer = p;
    t.base.length = len * 8;
    p += len;
    left -= len;
    t.base.user = (void *)(uintptr_t)((left == 0 || n == LCD_DMA_SLOTS - 1) ? 1 : 0);
    n++;
  }
  for (int i = 0; i < n; i++) {
    if (spi_device_queue_trans(dev, &slot[i].base, portMAX_DELAY) == ESP_OK) inFlight++;
    else {   // shouldn't happen; finish what was queued (none of it ends the part) and release
      lcdDmaWait();
      csHigh();
      if (doneCb) doneCb(doneArg);
      return;
    }
  }
}
