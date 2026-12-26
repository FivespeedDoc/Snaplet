#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
src=Sources
flags=()
name=SnapletLatency
if [[ "$#" == 1 ]]; then
    src="$1"
    flags=(-D BASELINE)
    name=SnapletBaseline
fi
out=".build/$name.app"
mkdir -p "$out/Contents/MacOS" .build/Modules
cat > "$out/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>org.example.$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path .build/Modules \
    ${flags[@]+"${flags[@]}"} Tools/LatencyChecks.swift "$src"/{Localization,Images,Recognition,CutoutEngine}.swift -o "$out/Contents/MacOS/$name"
codesign -fs - --timestamp=none --options runtime --entitlements Resources/Snaplet.entitlements "$out"
codesign --verify --strict "$out"
