#!/bin/bash
# Build the Play Store bundle (.aab) for Gimbless.
#
#   ./scripts/android-release.sh
#
# First run creates the upload key (android/gimbless-upload.jks + android/keystore.properties).
# BACK BOTH UP (password manager / drive). Neither is committed to git. With Play App Signing,
# Google holds the real app-signing key; this is only the upload key.
set -euo pipefail
cd "$(dirname "$0")/../android"

if [ -z "${JAVA_HOME:-}" ] || ! "$JAVA_HOME/bin/java" -version 2>&1 | grep -qE '"(17|21)'; then
  JAVA_HOME="$(/usr/libexec/java_home -v 21 2>/dev/null || /usr/libexec/java_home -v 17)"
  export JAVA_HOME
fi

if [ ! -f keystore.properties ]; then
  PASS="$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)"
  "$JAVA_HOME/bin/keytool" -genkeypair -v -keystore gimbless-upload.jks -alias upload \
    -keyalg RSA -keysize 4096 -validity 10000 -storepass "$PASS" -keypass "$PASS" \
    -dname "CN=Gimbless, O=Rudransh Tyagi, C=IN" >/dev/null
  printf "storeFile=gimbless-upload.jks\nstorePassword=%s\nkeyAlias=upload\nkeyPassword=%s\n" "$PASS" "$PASS" > keystore.properties
  chmod 600 keystore.properties gimbless-upload.jks
  echo "Created upload key: android/gimbless-upload.jks (password in android/keystore.properties). Back them up!"
fi

# Version code from the clock so every upload is unique.
./gradlew :app:bundleRelease -PversionCode="$(date +%y%m%d%H%M | cut -c1-9)" --console=plain -q
echo "Bundle: android/app/build/outputs/bundle/release/app-release.aab"
