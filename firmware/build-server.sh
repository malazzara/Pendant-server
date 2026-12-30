#!/usr/bin/env bash
# Builds the pendant firmware on the server from the latest code, so the pendant can
# update itself over Wi-Fi. Installed as `pendant-update`.
#   sudo pendant-update          pull the latest code and build
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-update"; exit 1; fi

REPO=/root/pendant-server
WORK=/opt/pendant/build
OUT=/var/lib/pendant/firmware
ENV_FILE=/etc/pendant/pendant.env
FQBN="esp32:esp32:esp32s3:FlashSize=32M,PartitionScheme=app5M_fat24M_32MB,PSRAM=opi,CDCOnBoot=cdc"
export PATH="$WORK/bin:$PATH"
URL=https://espressif.github.io/arduino-esp32/package_esp32_index.json
mkdir -p "$WORK/bin" "$OUT"

echo "==> Getting the latest code"
git -C "$REPO" pull -q
REV=$(git -C "$REPO" rev-parse --short HEAD)

if ! command -v arduino-cli &>/dev/null; then
  echo "==> Installing the build tools (first time only, a few minutes)"
  curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR="$WORK/bin" sh >/dev/null
fi
arduino-cli core list 2>/dev/null | grep -q "esp32:esp32 *3.3.10" || {
  arduino-cli core update-index --additional-urls "$URL" >/dev/null
  arduino-cli core install esp32:esp32@3.3.10 --additional-urls "$URL"
}

echo "==> Preparing libraries"
if [[ -d "$WORK/wsc" ]]; then git -C "$WORK/wsc" pull -q; else
  git clone -q --depth 1 https://github.com/waveshareteam/ESP32-S3-Touch-AMOLED-1.75C.git "$WORK/wsc"; fi
rsync -a --delete --exclude ArduinoJson "$WORK/wsc/examples/arduino/libraries/" "$WORK/libs/"
sed -i -e 's/^#define LV_MEM_CUSTOM 0/#define LV_MEM_CUSTOM 1/' \
  -e 's/^#define LV_DISP_DEF_REFR_PERIOD .*/#define LV_DISP_DEF_REFR_PERIOD 15/' \
  -e 's/^#define LV_USE_QRCODE 0/#define LV_USE_QRCODE 1/' \
  -e 's/^#define LV_COLOR_16_SWAP 0/#define LV_COLOR_16_SWAP 1/' \
  -e 's/^#define LV_INDEV_DEF_READ_PERIOD .*/#define LV_INDEV_DEF_READ_PERIOD 15/' \
  -e 's/^    #define LV_THEME_DEFAULT_DARK 0/    #define LV_THEME_DEFAULT_DARK 1/' \
  -e 's|#define LV_MEM_CUSTOM_INCLUDE <stdlib.h>|#define LV_MEM_CUSTOM_INCLUDE <esp32-hal-psram.h>|' \
  -e 's/#define LV_MEM_CUSTOM_ALLOC   malloc/#define LV_MEM_CUSTOM_ALLOC   ps_malloc/' \
  -e 's/#define LV_MEM_CUSTOM_REALLOC realloc/#define LV_MEM_CUSTOM_REALLOC ps_realloc/' "$WORK/libs/lv_conf.h"
if [[ ! -d "$WORK/libs/ArduinoJson" ]]; then
  arduino-cli lib install ArduinoJson >/dev/null
  cp -R "$HOME/Arduino/libraries/ArduinoJson" "$WORK/libs/ArduinoJson"
fi

echo "==> Building firmware $REV"
rm -rf "$WORK/sketch" && mkdir -p "$WORK/sketch"
cp -R "$REPO/firmware/pendant" "$WORK/sketch/pendant"
TOKEN=$(grep ^PENDANT_TOKEN= "$ENV_FILE" | cut -d= -f2)
DOMAIN=$(head -1 /etc/caddy/Caddyfile | awk '{print $1}')
# Over-the-air builds carry no Wi-Fi password: the pendant uses its saved networks.
sed -e "s|^#define SERVER_URL .*|#define SERVER_URL     \"https://$DOMAIN\"|" \
    -e "s|^#define DEVICE_TOKEN .*|#define DEVICE_TOKEN   \"$TOKEN\"|" \
    "$REPO/firmware/pendant/config.example.h" > "$WORK/sketch/pendant/config.h"
echo "#define FW_BUILD \"$REV\"" > "$WORK/sketch/pendant/build_info.h"
arduino-cli compile --build-property "compiler.optimization_flags=-O2" --fqbn "$FQBN" --libraries "$WORK/libs" --output-dir "$WORK/out" "$WORK/sketch/pendant" | tail -2

BIN="$WORK/out/pendant.ino.bin"
cp "$BIN" "$OUT/pendant.bin.tmp" && mv "$OUT/pendant.bin.tmp" "$OUT/pendant.bin"
python3 - "$OUT" "$REV" <<'EOF'
import hashlib, json, os, sys
out, rev = sys.argv[1], sys.argv[2]
data = open(os.path.join(out, "pendant.bin"), "rb").read()
json.dump({"build": rev, "size": len(data), "md5": hashlib.md5(data).hexdigest()}, open(os.path.join(out, "firmware.json"), "w"))
EOF
chown -R pendant:pendant "$OUT"
echo
echo "Firmware $REV is ready. The pendant installs it overnight while charging,"
echo "or right away from Settings > Software on the pendant."
