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
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
work=$(mktemp -d "$PWD/build/ipa.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/Payload"
ditto --norsrc "$app" "$work/Payload/AnhePlayer.app"
(cd "$work" && /usr/bin/zip -q -r -y unsigned.ipa Payload)
python3 scripts/verify_ipa.py "$work/unsigned.ipa" --version "$version" --build "$build" --require-wma
# 在解包后的临时副本上检查重签所需的 bundle 结构；临时签名不进入发布 IPA。
ditto -x -k "$work/unsigned.ipa" "$work/roundtrip"
check_app="$work/roundtrip/Payload/AnhePlayer.app"
/usr/bin/codesign --force --sign - "$check_app"
/usr/bin/codesign --verify --strict --deep "$check_app"
echo 'IPA 解包和临时签名检查通过；发布制品仍需用户侧载签名。'
if [[ "$package" == false ]]; then
  echo 'iPhone 真机编译与归档检查通过，未导出 IPA。'
  exit 0
fi
mv -f "$work/unsigned.ipa" build/AnhePlayer-unsigned.ipa
echo '生成待侧载签名的 build/AnhePlayer-unsigned.ipa'
