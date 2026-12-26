#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/Modules dist
app="dist/Snaplet.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
plutil -lint Resources/Info.plist Resources/Snaplet.entitlements
cp Resources/Info.plist "$app/Contents/"
for loc in Resources/*.lproj; do
  plutil -lint "$loc/InfoPlist.strings"
  mkdir -p "$app/Contents/Resources/$(basename "$loc")"
  cp "$loc/InfoPlist.strings" "$app/Contents/Resources/$(basename "$loc")/"
done
if [[ ! -f .build/Snaplet.icns || Tools/Icon.swift -nt .build/Snaplet.icns ]]; then
  xcrun swift -module-cache-path .build/Modules Tools/Icon.swift
fi
cp .build/Snaplet.icns "$app/Contents/Resources/"
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path .build/Modules Sources/*.swift -o "$app/Contents/MacOS/Snaplet"
codesign --force --sign - --timestamp=none --options runtime --entitlements Resources/Snaplet.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --keepParent --norsrc "$app" dist/Snaplet-Mac.zip
