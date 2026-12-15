#!/bin/bash
# 仅供当前 Mac 本地测试。公开发行另需 Developer ID 签名与公证。
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/dist"
mkdir -p "$out"
stage=$(mktemp -d "${TMPDIR:-/tmp}/NudgePackage.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
build="$stage/DerivedData"
xcodebuild -project Nudge/Nudge.xcodeproj -scheme Nudge -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$build" \
  NUDGE_ICLOUD=NO ONLY_ACTIVE_ARCH=YES SWIFT_TREAT_WARNINGS_AS_ERRORS=YES -quiet build
app="$build/Build/Products/Release/Nudge.app"
widget="Contents/PlugIns/NudgeWidget.appex"
test -d "$app/$widget"
codesign --verify --strict --deep "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
arch=$(lipo -archs "$app/Contents/MacOS/Nudge" | tr ' ' '-')
pkg="$out/Nudge-$version-$arch-local.pkg"
productbuild --component "$app" /Applications "$stage/local.pkg"
pkgutil --expand-full "$stage/local.pkg" "$stage/expanded"
payload=$(find "$stage/expanded" -type d -name Nudge.app -print -quit)
test -n "$payload"
test -d "$payload/$widget"
codesign --verify --strict --deep "$payload"
mv "$stage/local.pkg" "$pkg"
(cd "$out" && shasum -a 256 "${pkg##*/}" > "${pkg##*/}.sha256")
echo "本地测试包（安装包未签名、未公证） $pkg"
