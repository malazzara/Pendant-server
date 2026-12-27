#!/usr/bin/env bash
# Builds the pendant firmware and flashes it to the board (Mac).
# Usage:  bash firmware/flash.sh          build + upload
#         bash firmware/flash.sh log      also show the board's log afterwards
# Test switches (the pendant then offers the normal build as an update, so you can go back
# with Settings > Software > Update now, or it installs overnight):
#   PERF=1   show frames per second and CPU load at the bottom of the screen
#   SPI80=1  run the screen link at 80 MHz instead of 40 (faster drawing; test before keeping)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="$HOME/pendant/bin:$PATH"
WS_LIBS="$HOME/pendant/wsc/examples/arduino/libraries"
LIBS="$HOME/pendant/libs"   # our copy of Waveshare's libraries, with our LVGL settings
FQBN="esp32:esp32:esp32s3:FlashSize=32M,PartitionScheme=app5M_fat24M_32MB,PSRAM=opi,CDCOnBoot=cdc"

if [[ ! -f "$HERE/pendant/config.h" ]]; then
  cp "$HERE/pendant/config.example.h" "$HERE/pendant/config.h"
  echo "Created firmware/pendant/config.h. Open it, fill in your Wi-Fi, server address and token, then run this again:"
  echo "  open -e \"$HERE/pendant/config.h\""
  exit 1
fi
[[ -d "$WS_LIBS" ]] || { echo "Waveshare libraries not found at $WS_LIBS"; exit 1; }

# Our library folder: Waveshare's libraries, with LVGL allowed to use the big PSRAM.
mkdir -p "$LIBS"
rsync -a --delete --exclude ArduinoJson "$WS_LIBS/" "$LIBS/"
# LVGL keeps its objects in the 8 MB PSRAM, leaving fast internal memory for Wi-Fi and TLS.
sed -i '' -e 's/^#define LV_MEM_CUSTOM 0/#define LV_MEM_CUSTOM 1/' \
  -e 's/^#define LV_DISP_DEF_REFR_PERIOD .*/#define LV_DISP_DEF_REFR_PERIOD 15/' \
  -e 's/^#define LV_USE_QRCODE 0/#define LV_USE_QRCODE 1/' \
  -e 's/^#define LV_COLOR_16_SWAP 0/#define LV_COLOR_16_SWAP 1/' \
  -e 's/^#define LV_INDEV_DEF_READ_PERIOD .*/#define LV_INDEV_DEF_READ_PERIOD 15/' \
  -e 's/^    #define LV_THEME_DEFAULT_DARK 0/    #define LV_THEME_DEFAULT_DARK 1/' \
  -e 's|#define LV_MEM_CUSTOM_INCLUDE <stdlib.h>|#define LV_MEM_CUSTOM_INCLUDE <esp32-hal-psram.h>|' \
  -e 's/#define LV_MEM_CUSTOM_ALLOC   malloc/#define LV_MEM_CUSTOM_ALLOC   ps_malloc/' \
  -e 's/#define LV_MEM_CUSTOM_REALLOC realloc/#define LV_MEM_CUSTOM_REALLOC ps_realloc/' "$LIBS/lv_conf.h"
grep -q "LV_MEM_CUSTOM_ALLOC   ps_malloc" "$LIBS/lv_conf.h" || { echo "Couldn't set LVGL to use PSRAM"; exit 1; }
grep -q "^#define LV_USE_QRCODE 1" "$LIBS/lv_conf.h" || { echo "Couldn't turn on LVGL's QR codes"; exit 1; }
# LVGL draws pixels in the panel's byte order, so they go out without a swap (saves ~5 ms a frame).
grep -q "^#define LV_COLOR_16_SWAP 1" "$LIBS/lv_conf.h" || { echo "Couldn't set LVGL's byte order"; exit 1; }
TEST=""
if [[ "${PERF:-}" == 1 ]]; then
  sed -i '' -e 's/^#define LV_USE_PERF_MONITOR 0/#define LV_USE_PERF_MONITOR 1/' \
    -e 's/#define LV_USE_PERF_MONITOR_POS .*/#define LV_USE_PERF_MONITOR_POS LV_ALIGN_BOTTOM_MID/' "$LIBS/lv_conf.h"
  TEST="$TEST-perf"; echo "Test build: frame-rate meter on."
fi
EXTRA=""
if [[ "${SPI80:-}" == 1 ]]; then EXTRA="-DLCD_SPI_HZ=80000000"; TEST="$TEST-spi80"; echo "Test build: screen link at 80 MHz."; fi
if [[ ! -d "$LIBS/ArduinoJson" ]]; then
  echo "Installing ArduinoJson..."
  arduino-cli lib install ArduinoJson >/dev/null
  cp -R "$HOME/Documents/Arduino/libraries/ArduinoJson" "$LIBS/ArduinoJson"
fi

CFG="$HERE/pendant/config.h"
# Take the device token straight from the server, so it never has to be copied by hand.
HOST=$(grep '^#define SERVER_URL' "$CFG" | sed -E 's|.*https://([^"/]+).*|\1|')
SSH_HOST="$HOST"
[[ "$HOST" == *.sslip.io ]] && SSH_HOST=$(echo "${HOST%.sslip.io}" | tr '-' '.')
if T=$(ssh -o BatchMode=yes -o ConnectTimeout=6 "root@$SSH_HOST" "grep ^PENDANT_TOKEN= /etc/pendant/pendant.env | cut -d= -f2" 2>/dev/null) && [[ ${#T} -ge 20 ]]; then
  sed -i '' "s|^#define DEVICE_TOKEN.*|#define DEVICE_TOKEN   \"$T\"|" "$CFG"
  echo "Device token synced from the server."
else
  echo "(Couldn't fetch the token from the server; using the one in config.h.)"
fi
# Stamp the build with the code version, so wireless updates know what's installed.
echo "#define FW_BUILD \"$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null || echo dev)$TEST\"" > "$HERE/pendant/build_info.h"

PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
[[ -n "$PORT" ]] || { echo "Board not found. Check the USB cable, or do the BOOT-button routine."; exit 1; }
echo "Board on $PORT"

arduino-cli compile --build-property "compiler.optimization_flags=-O2" \
  --build-property "compiler.cpp.extra_flags=$EXTRA" --upload -p "$PORT" --fqbn "$FQBN" --libraries "$LIBS" "$HERE/pendant"

if [[ "${1:-}" == "log" ]]; then
  sleep 2
  PORT=$(ls /dev/cu.usbmodem* | head -1)
  arduino-cli monitor -p "$PORT" -c baudrate=115200
fi
