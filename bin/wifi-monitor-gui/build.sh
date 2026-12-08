#!/bin/bash
# WiFiMonitor.app をビルドする。引数を省略すると ~/Applications に配置する。
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-$HOME/Applications/WiFiMonitor.app}"
mkdir -p "$app/Contents/MacOS"
target="$(uname -m)-apple-macosx13.0"
swiftc -O -parse-as-library -swift-version 5 -target "$target" \
  -module-cache-path "${TMPDIR:-/tmp}/wifi-monitor-swift-module-cache" \
  -o "$app/Contents/MacOS/WiFiMonitor" main.swift monitor.swift storage.swift nest.swift
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "built: $app"
