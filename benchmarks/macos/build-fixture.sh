#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
destination="${1:?Pass an output directory}"
app="$destination/MacUseBenchProbe.app"
mkdir -p "$app/Contents/MacOS" "$destination/module-cache"
swiftc -module-cache-path "$destination/module-cache" "$here/BenchProbe.swift" -o "$app/Contents/MacOS/BenchProbe"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.macuse.benchmark.fixture</string>
<key>CFBundleExecutable</key><string>BenchProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>MacUseBenchProbe</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
