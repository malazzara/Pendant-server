#!/usr/bin/env bash
# Builds the pendant firmware and flashes it to the board (Mac).
# Usage:  bash firmware/flash.sh          build + upload
#         bash firmware/flash.sh log      show the board's log afterwards
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="$HOME/pendant/bin:$PATH"
LIBS="$HOME/pendant/wsc/examples/arduino/libraries"
FQBN="esp32:esp32:esp32s3:FlashSize=32M,PartitionScheme=app5M_fat24M_32MB,PSRAM=opi,CDCOnBoot=cdc"

if [[ ! -f "$HERE/pendant/config.h" ]]; then
  cp "$HERE/pendant/config.example.h" "$HERE/pendant/config.h"
  echo "Created firmware/pendant/config.h. Open it, fill in your Wi-Fi, server address and token, then run this again:"
  echo "  open -e \"$HERE/pendant/config.h\""
  exit 1
fi
[[ -d "$LIBS" ]] || { echo "Waveshare libraries not found at $LIBS"; exit 1; }

PORT=$(ls /dev/cu.usbmodem* 2>/dev/null | head -1 || true)
[[ -n "$PORT" ]] || { echo "Board not found. Check the USB cable, or do the BOOT-button routine."; exit 1; }
echo "Board on $PORT"

arduino-cli compile --upload -p "$PORT" --fqbn "$FQBN" --libraries "$LIBS" "$HERE/pendant"

if [[ "${1:-}" == "log" ]]; then
  sleep 2
  PORT=$(ls /dev/cu.usbmodem* | head -1)
  arduino-cli monitor -p "$PORT" -c baudrate=115200
fi
