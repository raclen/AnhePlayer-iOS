#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work=$(mktemp -d "$PWD/build/ipa.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcodebuild -project AnhePlayer.xcodeproj -scheme AnhePlayer -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath "$PWD/build/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
app="$PWD/build/DerivedData/Build/Products/Release-iphoneos/AnhePlayer.app"
plist="$app/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :DTPlatformName' "$plist")" = iphoneos
test "$(/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes:0' "$plist")" = audio
exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
test -x "$app/$exe"
xcrun lipo "$app/$exe" -verify_arch arm64
for file in Assets.car lx-bridge.js dawn.m4a dusk.m4a; do test -s "$app/$file"; done
mkdir "$work/Payload"
ditto "$app" "$work/Payload/AnhePlayer.app"
(cd "$work" && /usr/bin/zip -q -r -y unsigned.ipa Payload)
/usr/bin/unzip -tq "$work/unsigned.ipa"
mv -f "$work/unsigned.ipa" build/AnhePlayer-unsigned.ipa
echo '生成待侧载签名的 build/AnhePlayer-unsigned.ipa'
