#!/bin/zsh
# Release-Build: Universal-App (arm64 + x86_64, ab macOS 14) als dist/ClaudeTouch.zip.
set -e
cd "$(dirname "$0")"
VERSION=${1:-$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)}
OUT=dist; APP=$OUT/ClaudeTouch.app
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString ${VERSION#v}" "$APP/Contents/Info.plist"
cp scripts/hook.sh scripts/statusline.sh "$APP/Contents/Resources/"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14.0 -import-objc-header Private.h main.swift -o "$OUT/ClaudeTouch-$arch"
done
lipo -create "$OUT"/ClaudeTouch-arm64 "$OUT"/ClaudeTouch-x86_64 -output "$APP/Contents/MacOS/ClaudeTouch"
rm "$OUT"/ClaudeTouch-*
codesign -s - --force "$APP"
ditto -c -k --keepParent "$APP" "$OUT/ClaudeTouch.zip"
echo "Fertig: $OUT/ClaudeTouch.zip (Version ${VERSION#v})"
