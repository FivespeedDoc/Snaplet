#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=".build/SnapletWindowChecks.app"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources" .build/Modules
cat > "$out/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SnapletWindowChecks</string>
<key>CFBundleExecutable</key><string>SnapletWindowChecks</string>
<key>CFBundleIdentifier</key><string>org.example.SnapletWindowChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path .build/Modules \
  Tools/WindowChecks.swift Sources/{Localization,Images,Recording,Scroll,ScrollHUD,ScrollStream,ScrollLayout,HEVCWriter,Glass}.swift -o "$out/Contents/MacOS/SnapletWindowChecks"
codesign -fs - --timestamp=none --options runtime --entitlements Resources/Snaplet.entitlements "$out"
codesign --verify --strict "$out"
