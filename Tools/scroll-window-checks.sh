#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=".build/SnapletScrollChecks.app"
work=".build/scrollqa15"
mkdir -p "$out/Contents/MacOS" "$work/Modules"
export TMPDIR="$PWD/$work"
cat > "$out/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SnapletScrollChecks</string>
<key>CFBundleExecutable</key><string>SnapletScrollChecks</string>
<key>CFBundleIdentifier</key><string>org.example.SnapletScrollChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
xcrun swiftc -O -swift-version 5 -parse-as-library -D TESTS -target arm64-apple-macosx15.0 -module-cache-path "$work/Modules" \
    Tools/ScrollWindowChecks.swift Sources/{Localization,Images,Scroll,ScrollHUD,ScrollStream,ScrollLayout,Glass}.swift \
    -o "$out/Contents/MacOS/SnapletScrollChecks"
cat > "$work/qa.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
codesign --force --sign - --timestamp=none --options runtime --entitlements "$work/qa.entitlements" "$out"
codesign --verify --strict "$out"
