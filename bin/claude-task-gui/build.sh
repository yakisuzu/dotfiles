#!/bin/bash
# ClaudeTaskGUI.app をビルドして入れ替える。引数を省略すると ~/Applications に配置する。
set -euo pipefail
cd "$(dirname "$0")"
source ../macos-app-build.sh

app="${1:-$HOME/Applications/ClaudeTaskGUI.app}"
module_cache="${TMPDIR:-/tmp}/claude-task-gui-swift-module-cache"

assemble_bundle() {
  local bundle="$1" staging="$2"
  mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$staging/ClaudeTaskGUI.iconset"
  swift -module-cache-path "$module_cache" icon.swift "$staging/ClaudeTaskGUI.iconset"
  iconutil --convert icns --output "$bundle/Contents/Resources/ClaudeTaskGUI.icns" "$staging/ClaudeTaskGUI.iconset"
  swiftc -O -parse-as-library -swift-version 5 -module-cache-path "$module_cache" \
    -o "$bundle/Contents/MacOS/ClaudeTaskGUI" main.swift session-responses.swift ../macos-login-startup.swift
  cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>ClaudeTaskGUI</string>
  <key>CFBundleIconFile</key><string>ClaudeTaskGUI.icns</string>
  <key>CFBundleIdentifier</key><string>local.claude-task-gui</string>
  <key>CFBundleName</key><string>ClaudeTaskGUI</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Terminal.app の該当タブを前面に出すために使います</string>
</dict></plist>
PLIST
}

build_macos_app "$app" "$module_cache" assemble_bundle
