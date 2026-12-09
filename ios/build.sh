#!/bin/sh
# Regenerate the project and build for the simulator. Usage: ./build.sh
cd "$(dirname "$0")" || exit 1
XCODEGEN="${XCODEGEN:-$(command -v xcodegen || echo "$HOME/tools/xcodegen-dl/xcodegen.artifactbundle/xcodegen-2.49.0-macosx/bin/xcodegen")}"
"$XCODEGEN" generate --quiet || exit 1
LOG=build/last-build.log
mkdir -p build
if xcodebuild -project Pendant.xcodeproj -scheme Pendant -destination 'generic/platform=iOS Simulator' \
     -derivedDataPath build build > "$LOG" 2>&1; then
  grep -E "warning:" "$LOG" | grep -v "appintentsmetadataprocessor" | sort -u
  echo "BUILD OK"
else
  grep -E "error:" "$LOG" | sort -u
  echo "BUILD FAILED (full log: ios/$LOG)"
  exit 1
fi
