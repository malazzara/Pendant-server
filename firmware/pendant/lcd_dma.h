#pragma once
// Non-blocking pixel transfer to the CO5300 screen over QSPI (DMA, interrupt driven).
// The display library still sends the small commands (window, brightness); this only
// streams the pixel data, so LVGL can draw the next part of the screen meanwhile.
#include <stdint.h>

typedef void (*LcdDmaDoneCb)(void *arg);

// Adds our own device on the screen's SPI bus. The bus must be set up already
// (panel->begin()) with the library in shared-bus mode. Returns false on failure.
bool lcdDmaBegin(int csPin, int hz, LcdDmaDoneCb done, void *arg);

// Sends `count` pixels (RGB565 as LVGL draws them, little-endian) right after a RAMWR.
// Swaps the bytes in place (the buffer belongs to us until `done` runs), queues the
// transfer and returns at once. `done` runs from the SPI interrupt when it's finished.
void lcdDmaSend(uint16_t *px, uint32_t count);

// Blocks until nothing is in flight. Call before any other use of the screen's bus.
void lcdDmaWait();
