#!/bin/bash
# Archives one of the apps: archive.sh macOS|iOS <path.xcarchive>
# Signed later, by the export in testflight.yml: a real signature here would need a registered device.
set -euo pipefail
cd "$(dirname "$0")/.."
platform=$1 archive=$2
case $platform in
  # Signed for no one ("-"), so the archive keeps the sandbox entitlements the App Store wants.
  macOS) scheme=PixtureFrame; signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-) ;;
  iOS) scheme=PixtureFrameiOS; signing=(CODE_SIGNING_ALLOWED=NO) ;;
  *) echo "macOS or iOS?" >&2; exit 2 ;;
esac

log="${RUNNER_TEMP:-/tmp}/archive-$platform.log"
xcodebuild archive -project PixtureFrame.xcodeproj -scheme "$scheme" -configuration Release \
  -destination "generic/platform=$platform" -archivePath "$archive" "${signing[@]}" > "$log" 2>&1 \
  || { grep -E "error:" "$log" | sort -u | head -40; tail -30 "$log"; exit 1; }
grep -E "warning:" "$log" | sort -u | head -20 || true

app=$(ls -d "$archive"/Products/Applications/*.app)
if [ "$platform" = macOS ]; then
  info="$app/Contents/Info.plist"
  codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q com.apple.security.app-sandbox \
    || { echo "The archive lost its sandbox entitlements." >&2; exit 1; }
else
  info="$app/Info.plist"
fi
echo "$platform: $(plutil -extract CFBundleShortVersionString raw "$info") ($(plutil -extract CFBundleVersion raw "$info"))"
