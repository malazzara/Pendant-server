// lcd_dma.cpp: see lcd_dma.h.
#include "lcd_dma.h"
#include <Arduino.h>
#include <driver/spi_master.h>
#include <soc/gpio_reg.h>

#define LCD_DMA_HOST SPI2_HOST        // the bus Arduino_ESP32QSPI sets up
#define LCD_DMA_CHUNK 16384           // bytes per transaction: the bus allows (1024 * 16) + 8
#define LCD_DMA_SLOTS 4               // pixel chunks: enough for a 32-line part (2)

// What each queued transaction does with chip select, in its `user` field.
#define T_CS_LOW  1   // lower it before (starts a command)
#define T_CS_HIGH 2   // raise it after (ends a command)
#define T_DONE    4   // the part is finished: tell LVGL

static spi_device_handle_t dev = nullptr;
static spi_transaction_ext_t slot[LCD_DMA_SLOTS];
static int inFlight = 0;
static int cs = -1;
static int colOffset = 0, rowOffset = 0;
static bool swapBytes = true;
static int panelRows = 0;
static int winX1 = -1, winX2 = -1, nextRow = -1;   // the panel's current window, and where writing goes on
static LcdDmaDoneCb doneCb = nullptr;
static void *doneArg = nullptr;

static inline void IRAM_ATTR csHigh() {
  if (cs < 32) REG_WRITE(GPIO_OUT_W1TS_REG, 1UL << cs);
  else REG_WRITE(GPIO_OUT1_W1TS_REG, 1UL << (cs - 32));
}
static inline void IRAM_ATTR csLow() {
  if (cs < 32) REG_WRITE(GPIO_OUT_W1TC_REG, 1UL << cs);
  else REG_WRITE(GPIO_OUT1_W1TC_REG, 1UL << (cs - 32));
}

// Both run in the SPI interrupt, around each transaction.
static void IRAM_ATTR preCb(spi_transaction_t *t) {
  if ((uintptr_t)t->user & T_CS_LOW) csLow();
}
static void IRAM_ATTR postCb(spi_transaction_t *t) {
  uintptr_t u = (uintptr_t)t->user;
  if (u & T_CS_HIGH) csHigh();
  if ((u & T_DONE) && doneCb) doneCb(doneArg);
}

bool lcdDmaBegin(int csPin, int hz, int rows, int colOff, int rowOff, bool swap, LcdDmaDoneCb done, void *arg) {
  cs = csPin;
  panelRows = rows;
  colOffset = colOff;
  rowOffset = rowOff;
  swapBytes = swap;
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
  cfg.pre_cb = preCb;
  cfg.post_cb = postCb;
  if (spi_bus_add_device(LCD_DMA_HOST, &cfg, &dev) != ESP_OK) { dev = nullptr; return false; }
  // Hold the bus: then the window commands (polling) and the pixels (queued) don't hand it
  // back and forth, which cost ~0.2 ms per command. lcdDmaPause() lends it to the library.
  spi_device_acquire_bus(dev, portMAX_DELAY);
  return true;
}

void lcdDmaPause() {
  if (!dev) return;
  lcdDmaWait();
  spi_device_release_bus(dev);
  winX1 = winX2 = nextRow = -1;   // the library may move the window
}

void lcdDmaResume() {
  if (dev) spi_device_acquire_bus(dev, portMAX_DELAY);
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

// A command with two 16-bit values (column or row range), sent on one line like the library.
static void windowCmd(spi_transaction_ext_t &t, uint8_t c, uint16_t a, uint16_t b) {
  memset(&t, 0, sizeof(t));
  t.base.flags = SPI_TRANS_USE_TXDATA | SPI_TRANS_MULTILINE_CMD | SPI_TRANS_MULTILINE_ADDR;
  t.base.cmd = 0x02;
  t.base.addr = ((uint32_t)c) << 8;
  t.base.tx_data[0] = a >> 8;
  t.base.tx_data[1] = a;
  t.base.tx_data[2] = b >> 8;
  t.base.tx_data[3] = b;
  t.base.length = 32;
  t.base.user = nullptr;   // chip select is handled by the caller
}

void lcdDmaDraw(int x, int y, int w, int h, uint16_t *px) {
  lcdDmaWait();   // collect the previous part's results (it has normally finished already)
  uint32_t count = (uint32_t)w * h;

  if (swapBytes) {   // LVGL drew little-endian RGB565; the panel wants the high byte first
    uint32_t *wd = (uint32_t *)px;
    for (uint32_t i = 0, n = count / 2; i < n; i++) {
      uint32_t v = wd[i];
      wd[i] = ((v & 0x00FF00FFu) << 8) | ((v >> 8) & 0x00FF00FFu);
    }
    if (count & 1) px[count - 1] = (uint16_t)((px[count - 1] << 8) | (px[count - 1] >> 8));
  }

  // The window: two tiny commands, sent right here (polling: the bus is idle now, and an
  // interrupt per command costs more than the command itself).
  x += colOffset;
  y += rowOffset;
  // A part that starts right where the last one ended (same columns, next row: the strips
  // of a full redraw) needs no window at all: the panel carries on writing ("continue").
  // So a new window always runs to the bottom of the screen.
  static spi_transaction_ext_t win;
  bool carryOn = x == winX1 && x + w - 1 == winX2 && y == nextRow;
  if (!carryOn) {
    if (x != winX1 || x + w - 1 != winX2) {
      windowCmd(win, 0x2A, x, x + w - 1);       // columns
      csLow(); spi_device_polling_transmit(dev, &win.base); csHigh();
      winX1 = x; winX2 = x + w - 1;
    }
    windowCmd(win, 0x2B, y, rowOffset + panelRows - 1);   // rows: from here to the bottom
    csLow(); spi_device_polling_transmit(dev, &win.base); csHigh();
  }
  nextRow = y + h;

  int n = 0;
  uint8_t *p = (uint8_t *)px;
  uint32_t left = count * 2;
  bool first = true;
  while (left && n < LCD_DMA_SLOTS) {
    uint32_t len = left > LCD_DMA_CHUNK ? LCD_DMA_CHUNK : left;
    spi_transaction_ext_t &t = slot[n];
    memset(&t, 0, sizeof(t));
    if (first) {   // "write pixels": from the top of the window (RAMWR, 0x2C) or carry on (0x3C)
      t.base.flags = SPI_TRANS_MODE_QIO;
      t.base.cmd = 0x32;
      t.base.addr = carryOn ? 0x003C00 : 0x002C00;
    } else {       // more of the same stream: no command or address phase
      t.base.flags = SPI_TRANS_MODE_QIO | SPI_TRANS_VARIABLE_CMD | SPI_TRANS_VARIABLE_ADDR | SPI_TRANS_VARIABLE_DUMMY;
    }
    t.base.tx_buffer = p;
    t.base.length = len * 8;
    p += len;
    left -= len;
    uintptr_t u = first ? T_CS_LOW : 0;
    if (left == 0 || n == LCD_DMA_SLOTS - 1) u |= T_CS_HIGH | T_DONE;
    t.base.user = (void *)u;
    first = false;
    n++;
  }
  for (int i = 0; i < n; i++) {
    if (spi_device_queue_trans(dev, &slot[i].base, portMAX_DELAY) == ESP_OK) inFlight++;
    else {   // shouldn't happen; finish what was queued and release the part
      lcdDmaWait();
      csHigh();
      if (doneCb) doneCb(doneArg);
      return;
    }
  }
}
