#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=".build/SnapletChecks.app"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources" .build/Modules
cat > "$out/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SnapletChecks</string>
<key>CFBundleExecutable</key><string>SnapletChecks</string>
<key>CFBundleIdentifier</key><string>org.example.SnapletChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
if [[ -f Tests/SampleClip.mp4 ]]; then cp Tests/SampleClip.mp4 "$out/Contents/Resources/"; fi
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path .build/Modules \
    Tools/Checks.swift Tools/Acceleration.swift Tools/WriterChecks.swift Sources/{Localization,Images,MovieExport,Recognition,HEVCWriter,CutoutEngine,GainMap,StillImage,CaptureGeometry}.swift Tests/{MovieExport,Recognition,Cutout,GainMap}Tests.swift -o "$out/Contents/MacOS/SnapletChecks"
codesign -fs - --timestamp=none --options runtime --entitlements Resources/Snaplet.entitlements "$out"
codesign --verify --strict "$out"
