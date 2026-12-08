#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=~/Applications/ClaudeTouch.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
swiftc -O -swift-version 5 -import-objc-header Private.h main.swift -o "$APP/Contents/MacOS/ClaudeTouch"
codesign -s "ClaudeTouch Local Signing" --force "$APP" 2>/dev/null || codesign -s - --force "$APP"
# Neue Signatur = neue App für macOS: alten Bedienungshilfen-Eintrag löschen, damit die Freigabe sauber neu erteilt wird.
# Nur nötig, falls ad-hoc signiert wurde:
# tccutil reset Accessibility de.anton.claudetouch >/dev/null 2>&1 || true
echo "Gebaut: $APP"
mkdir -p ~/.claude/touchbar && cp scripts/hook.sh scripts/statusline.sh ~/.claude/touchbar/
