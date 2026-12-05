#!/bin/bash
# Captures the App Store screenshots (6.9" iPhone, 1320x2868) from the simulator using the
# DEBUG-only demo mode (illustrated performer, no camera, no real faces). Output: store/appstore/.
set -euo pipefail
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
cd "$(dirname "$0")/.."

DEVICE_NAME="${DEVICE_NAME:-iPhone 17 Pro Max}"
UDID="$(xcrun simctl list devices available | grep -m1 "    $DEVICE_NAME (" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
[ -n "$UDID" ] || { echo "Simulator '$DEVICE_NAME' not found"; exit 1; }
BUNDLE=com.rudransh.followcam
OUT=store/appstore
mkdir -p "$OUT"

if command -v xcodegen >/dev/null; then xcodegen generate >/dev/null; fi
xcodebuild -project FollowCam.xcodeproj -scheme FollowCam -configuration Debug \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build build -quiet
APP=build/Build/Products/Debug-iphonesimulator/FollowCam.app

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
xcrun simctl install "$UDID" "$APP"

shot() { # name wait-seconds args...
  local name="$1" wait="$2"; shift 2
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl launch "$UDID" "$BUNDLE" -FCDemo -use60fps YES "$@" >/dev/null
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot --type=png "$OUT/$name.png" >/dev/null 2>&1
  echo "captured $OUT/$name.png"
}

shot 01-follow        5   -mode follow   -showDebug NO
shot 02-bounce-debug  6.2 -mode bounce   -showDebug YES
shot 03-beat-sync     5   -mode beatSync -showDebug NO -FCDemoSong
shot 04-settings      4   -mode pushIn   -showDebug NO -FCDemoShowSettings
shot 05-recording     6   -mode bounce   -showDebug NO -countdown NO -FCDemoRecord
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
xcrun simctl status_bar "$UDID" clear
