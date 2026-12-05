#!/bin/bash
# Records the App Review demo video of Gimbless on a USB-connected iPhone.
#
#   scripts/review-demo.sh <WebDriverAgent .xctestrun> <device UDID> <phone IP> <out.mp4>
#
# Needs: a WebDriverAgent build for the phone (appium/WebDriverAgent, built with
# xcodebuild build-for-testing and your team), Settings > Developer > UI Automation
# on, the phone unlocked on the same Wi-Fi, the demo song already in Files, the
# terminal allowed to use the camera (screen capture), and ffmpeg.
#
# The screen capture starts first because starting it re-enumerates the phone's
# USB, which would drop an XCUITest session that was already running.
set -euo pipefail
XCTESTRUN=$1 UDID=$2 IP=$3 OUT=$4
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
REC="$WORK/iphone-rec" RAW="$WORK/raw.mov" STOP="$WORK/stop"

swiftc -O "$HERE/iphone-screen-record.swift" -o "$REC"
"$REC" "$RAW" "$STOP" 600 > "$WORK/rec.log" 2>&1 &
REC_PID=$!
until grep -q "recording started" "$WORK/rec.log"; do sleep 0.2; done
START=$(python3 -c "import time; print(time.time())")
echo "capture running"

xcodebuild test-without-building -xctestrun "$XCTESTRUN" -destination "id=$UDID" > "$WORK/wda.log" 2>&1 &
WDA_PID=$!
until curl -s -m 3 "http://$IP:8100/status" | grep -q '"ready"'; do sleep 2; done
echo "WDA ready"

python3 -I "$HERE/review-demo.py" "http://$IP:8100" "$START" | tee "$WORK/demo.log"
touch "$STOP"; wait $REC_PID || true
kill $WDA_PID 2>/dev/null || true

FROM=$(sed -n 's/.*MARKER \([0-9.]*\).*/\1/p' "$WORK/demo.log")
TO=$(sed -n 's/.*END \([0-9.]*\).*/\1/p' "$WORK/demo.log")
ffmpeg -v error -y -ss "$FROM" -to "$TO" -i "$RAW" \
  -vf "scale=886:1920:flags=lanczos,format=yuv420p" -c:v libx264 -preset slow -crf 22 \
  -movflags +faststart -an "$OUT"
echo "saved $OUT (work files in $WORK)"
