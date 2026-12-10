#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "$#:${1-}" in
  0:) package=true ;;
  1:--check) package=false ;;
  *) printf '用法：%s [--check]\n' "$0" >&2; exit 2 ;;
esac
sdk_version=$(xcrun --sdk iphoneos --show-sdk-version)
if (( ${sdk_version%%.*} < 26 )); then
  echo '需要选择带有 iOS 26 SDK 的 Xcode（App 最低仍支持 iOS 16）。' >&2
  exit 1
fi
mkdir -p build
bash native/wma/build.sh ios-arm64
xcodebuild -project AnhePlayer.xcodeproj -scheme AnhePlayer -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath "$PWD/build/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
app="$PWD/build/DerivedData/Build/Products/Release-iphoneos/AnhePlayer.app"
plist="$app/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :DTPlatformName' "$plist")" = iphoneos
test "$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$plist")" = 16.0
test "$(/usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes:0' "$plist")" = audio
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDocumentTypes:0:LSItemContentTypes:0' "$plist")" = com.netscape.javascript-source
exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
test -x "$app/$exe"
xcrun lipo "$app/$exe" -verify_arch arm64
for file in Assets.car lx-bridge.js dawn.m4a dusk.m4a; do test -s "$app/$file"; done
for file in NOTICE.md LICENSE.LGPL-3.0 LICENSE.GPL-3.0; do test -s "$app/WMA-Licenses/$file"; done
if [[ "$package" == false ]]; then
  echo 'iPhone 真机编译与资源校验通过，未生成 IPA。'
  exit 0
fi
work=$(mktemp -d "$PWD/build/ipa.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/Payload"
ditto "$app" "$work/Payload/AnhePlayer.app"
(cd "$work" && /usr/bin/zip -q -r -y unsigned.ipa Payload)
/usr/bin/unzip -tq "$work/unsigned.ipa"
mv -f "$work/unsigned.ipa" build/AnhePlayer-unsigned.ipa
echo '生成待侧载签名的 build/AnhePlayer-unsigned.ipa'
