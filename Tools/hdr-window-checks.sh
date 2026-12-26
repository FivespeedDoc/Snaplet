#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=".build/SnapletHDRWindowChecks.app"
mkdir -p "$out/Contents/MacOS" .build/gain14/Modules
cat > "$out/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SnapletHDRWindowChecks</string>
<key>CFBundleExecutable</key><string>SnapletHDRWindowChecks</string>
<key>CFBundleIdentifier</key><string>org.example.SnapletHDRWindowChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path .build/gain14/Modules \
    Tools/HDRWindowChecks.swift Sources/{GainMap,Localization,Images,CaptureGeometry,StillImage}.swift -o "$out/Contents/MacOS/SnapletHDRWindowChecks"
# This diagnostic only needs the app sandbox. It has no microphone or file entitlements.
entitlements="$(mktemp .build/gain14/checks.XXXXXX)"
trap 'rm -f "$entitlements"' EXIT
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
codesign --force --sign - --timestamp=none --options runtime --entitlements "$entitlements" "$out"
codesign --verify --strict "$out"
