#!/bin/zsh
# Lokaler Build: baut ~/Applications/ClaudeTouch.app für diesen Mac.
set -e
cd "$(dirname "$0")"
APP=~/Applications/ClaudeTouch.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp scripts/hook.sh scripts/statusline.sh "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -import-objc-header Private.h main.swift -o "$APP/Contents/MacOS/ClaudeTouch"
# Festes Zertifikat, damit die Bedienungshilfen-Freigabe Neubauten übersteht (siehe README), sonst ad hoc.
codesign -s "ClaudeTouch Local Signing" --force "$APP" 2>/dev/null || codesign -s - --force "$APP"
echo "Gebaut: $APP"
