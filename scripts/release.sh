#!/bin/bash
# Archive FollowCam and upload it to App Store Connect in one go.
#
#   ./scripts/release.sh <TEAM_ID>
#
# Needs: the paid Apple Developer team signed in under Xcode > Settings > Accounts, and the
# app already created in App Store Connect with bundle id com.rudransh.followcam.
# The build number is set from the clock, so every upload is unique.
set -euo pipefail
# Xcode's export shells out to `rsync -E`; a Homebrew rsync earlier on PATH doesn't support it
# ("Copy failed"). Make sure Apple's tools win.
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

TEAM_ID="${1:?usage: ./scripts/release.sh <TEAM_ID>  (find it at developer.apple.com > Membership)}"
cd "$(dirname "$0")/.."

BUILD_NUMBER="$(date +%Y%m%d%H%M)"
ARCHIVE="build-release/FollowCam.xcarchive"
EXPORT_OPTS="build-release/ExportOptions.plist"
mkdir -p build-release

if command -v xcodegen >/dev/null; then xcodegen generate >/dev/null; fi

cat > "$EXPORT_OPTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>${TEAM_ID}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST

echo "Archiving build ${BUILD_NUMBER}..."
xcodebuild -project FollowCam.xcodeproj -scheme FollowCam -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM_ID" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  archive | grep -E "error|warning:|ARCHIVE" || true

[ -d "$ARCHIVE" ] || { echo "Archive failed"; exit 1; }

echo "Uploading to App Store Connect..."
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$EXPORT_OPTS" \
  -exportPath build-release/export -allowProvisioningUpdates

echo "Done. Build ${BUILD_NUMBER} appears in App Store Connect > TestFlight after processing (~10-30 min)."
