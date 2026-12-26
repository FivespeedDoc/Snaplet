#!/bin/bash
# From the Snaplet project root, run this script with no arguments.
# For a 1.0.1 comparison, pass --v101 followed by that version's Sources directory.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
build=.build/screenBench
mkdir -p "$build/Modules"
if [[ "$#" == 0 ]]; then
    source_dir=Sources
    variant=current
    extra=("$source_dir/Localization.swift" "$source_dir/Glass.swift" "$source_dir/ScrollHUD.swift" "$source_dir/ScrollStream.swift" "$source_dir/ScrollLayout.swift")
elif [[ "$#" == 2 && "$1" == --v101 ]]; then
    source_dir="$2"
    variant=v101
    extra=(-D SNAPLET_101)
else
    echo "usage: $0 [--v101 path/to/1.0.1/Sources]" >&2
    exit 1
fi
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 \
    -module-cache-path "$build/Modules" "$source_dir"/{Images,CaptureGeometry,Scroll}.swift \
    "${extra[@]}" "$script_dir/ScreenBench.swift" -o "$build/$variant"
"$build/$variant"
