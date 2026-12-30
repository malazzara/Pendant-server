#pragma once
// Non-blocking pixel transfer to the CO5300 screen over QSPI (DMA, interrupt driven).
// Each part of the screen goes out as queued transactions (column range, row range, pixels),
// so LVGL draws the next part meanwhile and nothing here waits on the bus. The display
// library still sends the other commands (setup, brightness).
#include <stdint.h>

typedef void (*LcdDmaDoneCb)(void *arg);

// Adds our own device on the screen's SPI bus. The bus must be set up already
// (panel->begin()) with the library in shared-bus mode. rows: the panel's height. colOff/rowOff: the panel's offsets
// (as given to the library). swap: LVGL draws little-endian RGB565, so swap the bytes here
// (false when LVGL already draws them swapped, LV_COLOR_16_SWAP). Returns false on failure.
bool lcdDmaBegin(int csPin, int hz, int rows, int colOff, int rowOff, bool swap, LcdDmaDoneCb done, void *arg);

// Sends a w x h block of pixels at (x, y). May swap the bytes in place (the buffer belongs
// to us until `done` runs), queues the transfer and returns at once. `done` runs from the
// SPI interrupt when it's finished.
void lcdDmaDraw(int x, int y, int w, int h, uint16_t *px);

// Blocks until nothing is in flight.
void lcdDmaWait();

// This device holds the screen's bus. Around any use of the display library (brightness,
// sleep), call lcdDmaPause() before and lcdDmaResume() after.
void lcdDmaPause();
void lcdDmaResume();
