#!/bin/bash
# Builds the App Store screenshots (6.9" iPhone, 1320x2868) end to end:
#  1. downloads the Pexels clips (store/appstore/SOURCES.md) into a cache dir,
#  2. records Vision tracking for each clip on the Mac (shared/tools/screenshots/track.swift),
#  3. runs the real app in the iPhone 17 Pro Max simulator on that footage (DEBUG demo mode:
#     -FCDemo -FCDemoVideo <clip> -FCDemoTrack <json>) and captures raw screens,
#  4. composes the marketing frames (shared/tools/screenshots/compose.swift) into store/appstore/.
# Nothing is uploaded; scripts/appstore-metadata.py does that.
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
cd "$(dirname "$0")/.."

CACHE="${CACHE:-$HOME/Library/Caches/gimbless-screenshots}"
DEVICE_NAME="${DEVICE_NAME:-iPhone 17 Pro Max}"
UDID="$(xcrun simctl list devices available | grep -m1 "    $DEVICE_NAME (" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
[ -n "$UDID" ] || { echo "Simulator '$DEVICE_NAME' not found"; exit 1; }
BUNDLE=com.rudransh.followcam
mkdir -p "$CACHE/raw" "$CACHE/bin"

# 1. Footage.
for id in 8118116 6322571 8042854 8688926; do
  [ -s "$CACHE/v$id.mp4" ] || curl -sSL -A "Mozilla/5.0" -o "$CACHE/v$id.mp4" "https://www.pexels.com/download/video/$id/"
done

# 2. Offline tracking.
swiftc -O -o "$CACHE/bin/track" shared/tools/screenshots/track.swift
swiftc -O -o "$CACHE/bin/compose" shared/tools/screenshots/compose.swift
for id in 8118116 6322571 8042854 8688926; do
  [ -s "$CACHE/v$id.json" ] || "$CACHE/bin/track" "$CACHE/v$id.mp4" "$CACHE/v$id.json"
done

# 3. Raw app screens.
if command -v xcodegen >/dev/null; then xcodegen generate >/dev/null; fi
xcodebuild -project FollowCam.xcodeproj -scheme FollowCam -configuration Debug \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build build -quiet
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
xcrun simctl install "$UDID" build/Build/Products/Debug-iphonesimulator/FollowCam.app

shot() { # n clip wait-seconds args...
  local n="$1" clip="$2" wait="$3"; shift 3
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE" -FCDemo -FCDemoVideo "$CACHE/v$clip.mp4" -FCDemoTrack "$CACHE/v$clip.json" \
    -use60fps YES "$@" >/dev/null
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot --type=png "$CACHE/raw/$n.png" >/dev/null 2>&1
  echo "captured raw $n"
}
shot warmup 8118116 12 -mode follow -showDebug NO   # first launch is slow
shot 1 8118116 8  -mode follow   -showDebug NO
shot 2 6322571 30 -mode bounce   -showDebug YES -bounceStrength 1.4
shot 3 8042854 8  -mode beatSync -showDebug NO -FCDemoSong -cropSize 0.85
shot 4 8688926 10 -mode bounce   -showDebug NO -countdown NO -FCDemoRecord
shot 5 8118116 7  -mode pushIn   -showDebug NO -FCDemoShowSettings
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
xcrun simctl status_bar "$UDID" clear

# 4. Marketing frames.
"$CACHE/bin/compose" "$CACHE/raw" store/appstore
echo "Done: store/appstore/*.png"
