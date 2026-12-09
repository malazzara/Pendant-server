#!/usr/bin/env bash
# Builds the pendant firmware and flashes it to the board (Mac).
# Usage:  bash firmware/flash.sh          build + upload
#         bash firmware/flash.sh log      also show the board's log afterwards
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
  -e 's/^#define LV_INDEV_DEF_READ_PERIOD .*/#define LV_INDEV_DEF_READ_PERIOD 15/' \
  -e 's/^    #define LV_THEME_DEFAULT_DARK 0/    #define LV_THEME_DEFAULT_DARK 1/' \
  -e 's|#define LV_MEM_CUSTOM_INCLUDE <stdlib.h>|#define LV_MEM_CUSTOM_INCLUDE <esp32-hal-psram.h>|' \
  -e 's/#define LV_MEM_CUSTOM_ALLOC   malloc/#define LV_MEM_CUSTOM_ALLOC   ps_malloc/' \
  -e 's/#define LV_MEM_CUSTOM_REALLOC realloc/#define LV_MEM_CUSTOM_REALLOC ps_realloc/' "$LIBS/lv_conf.h"
grep -q "LV_MEM_CUSTOM_ALLOC   ps_malloc" "$LIBS/lv_conf.h" || { echo "Couldn't set LVGL to use PSRAM"; exit 1; }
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
echo "#define FW_BUILD \"$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null || echo dev)\"" > "$HERE/pendant/build_info.h"

PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
[[ -n "$PORT" ]] || { echo "Board not found. Check the USB cable, or do the BOOT-button routine."; exit 1; }
echo "Board on $PORT"

arduino-cli compile --build-property "compiler.optimization_flags=-O2" --upload -p "$PORT" --fqbn "$FQBN" --libraries "$LIBS" "$HERE/pendant"

if [[ "${1:-}" == "log" ]]; then
  sleep 2
  PORT=$(ls /dev/cu.usbmodem* | head -1)
  arduino-cli monitor -p "$PORT" -c baudrate=115200
fi
