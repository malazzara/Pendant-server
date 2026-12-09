#!/bin/bash
# Archive the app and upload it to App Store Connect (TestFlight).
# Bump CURRENT_PROJECT_VERSION in project.yml first: every upload needs a new build number.
set -euo pipefail
cd "$(dirname "$0")"
XCODEGEN="${XCODEGEN:-$(command -v xcodegen || echo "$HOME/tools/xcodegen-dl/xcodegen.artifactbundle/xcodegen-2.49.0-macosx/bin/xcodegen")}"
"$XCODEGEN" generate -q
OUT=build/release
rm -rf "$OUT" && mkdir -p "$OUT"
cat > "$OUT/ExportOptions.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>55JAWAKBS3</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
echo "Archiving (log: $OUT/archive.log)..."
xcodebuild archive -project Pendant.xcodeproj -scheme Pendant -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$OUT/Pendant.xcarchive" \
  -allowProvisioningUpdates > "$OUT/archive.log" 2>&1 || { grep -E "error:" "$OUT/archive.log" | head -20; echo "ARCHIVE FAILED"; exit 1; }
echo "Uploading (log: $OUT/upload.log)..."
xcodebuild -exportArchive -archivePath "$OUT/Pendant.xcarchive" -exportOptionsPlist "$OUT/ExportOptions.plist" \
  -exportPath "$OUT/export" -allowProvisioningUpdates > "$OUT/upload.log" 2>&1 || { grep -iE "error" "$OUT/upload.log" | head -20; echo "UPLOAD FAILED"; exit 1; }
echo "UPLOAD OK: build $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$OUT/Pendant.xcarchive/Products/Applications/Pendant.app/Info.plist"). It shows in TestFlight after Apple's processing (5-15 min)."
