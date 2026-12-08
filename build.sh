#!/bin/bash
# Builds build/ScratchNote.app (universal: Apple Silicon + Intel).
#   ./build.sh           build only
#   ./build.sh install   build, copy to /Applications and launch
set -euo pipefail
cd "$(dirname "$0")"

VERSION="$(cat VERSION)"
APP=build/ScratchNote.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 \
    -target "$arch-apple-macos13.0" \
    Sources/*.swift \
    -o "build/ScratchNote-$arch"
done
lipo -create -output "$APP/Contents/MacOS/ScratchNote" build/ScratchNote-arm64 build/ScratchNote-x86_64
rm build/ScratchNote-arm64 build/ScratchNote-x86_64

cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP ($VERSION)"

if [[ "${1:-}" == "install" ]]; then
  pkill -x ScratchNote 2>/dev/null && sleep 1 || true
  rm -rf /Applications/ScratchNote.app
  cp -R "$APP" /Applications/
  open /Applications/ScratchNote.app
  echo "Installed to /Applications and launched. Press ⌥N."
fi
