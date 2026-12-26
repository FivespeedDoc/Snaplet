#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=".build/SnapletFastScrollChecks.app"
work=".build/rapidqa16"
mkdir -p "$out/Contents/MacOS" "$work/Modules"
export TMPDIR="$PWD/$work"
cat > "$out/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SnapletFastScrollChecks</string>
<key>CFBundleExecutable</key><string>SnapletFastScrollChecks</string>
<key>CFBundleIdentifier</key><string>org.example.SnapletFastScrollChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
xcrun swiftc -O -swift-version 5 -parse-as-library -D TESTS -target arm64-apple-macosx15.0 -module-cache-path "$work/Modules" \
    Tools/FastScrollChecks.swift Sources/{Scroll,ScrollLayout,ScrollHUD,ScrollStream,Glass,Localization,Images}.swift \
    -o "$out/Contents/MacOS/SnapletFastScrollChecks"
cat > "$work/qa.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
codesign --force --sign - --timestamp=none --options runtime --entitlements "$work/qa.entitlements" "$out"
codesign --verify --strict "$out"
