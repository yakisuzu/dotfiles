#!/bin/bash
# WiFiMonitor.app をビルドして入れ替える。引数を省略すると ~/Applications に配置する。
set -euo pipefail
cd "$(dirname "$0")"
source ../macos-app-build.sh

app="${1:-$HOME/Applications/WiFiMonitor.app}"
module_cache="${TMPDIR:-/tmp}/wifi-monitor-swift-module-cache"

assemble_bundle() {
  local bundle="$1" staging="$2" target
  mkdir -p "$staging/WiFiMonitor.iconset" "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
  swift -module-cache-path "$module_cache" icon.swift "$staging/WiFiMonitor.iconset"
  iconutil --convert icns --output "$bundle/Contents/Resources/WiFiMonitor.icns" "$staging/WiFiMonitor.iconset"

  target="$(uname -m)-apple-macosx13.0"
  swiftc -O -parse-as-library -swift-version 5 -target "$target" \
    -module-cache-path "$module_cache" \
    -o "$bundle/Contents/MacOS/WiFiMonitor" main.swift monitor.swift storage.swift nest.swift ../macos-login-startup.swift
  cp Info.plist "$bundle/Contents/Info.plist"
}

build_macos_app "$app" "$module_cache" assemble_bundle
