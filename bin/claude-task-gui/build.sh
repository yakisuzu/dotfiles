#!/bin/bash
# ClaudeTaskGUI.app を ~/Applications にビルドする (Xcode 不要、Command Line Tools の swiftc のみ)
set -euo pipefail
cd "$(dirname "$0")"
app="$HOME/Applications/ClaudeTaskGUI.app"
mkdir -p "$app/Contents/MacOS"
swiftc -O -parse-as-library -swift-version 5 -o "$app/Contents/MacOS/ClaudeTaskGUI" main.swift
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>ClaudeTaskGUI</string>
  <key>CFBundleIdentifier</key><string>local.claude-task-gui</string>
  <key>CFBundleName</key><string>ClaudeTaskGUI</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Terminal.app の該当タブを前面に出すために使います</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "built: $app"
