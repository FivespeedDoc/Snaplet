#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/Modules
if [[ "$#" == 0 ]]; then
    inputs=(Sources/Localization.swift Sources/Images.swift)
    out=.build/Benchmark
elif [[ "$#" == 2 && "$1" == --v101 ]]; then
    inputs=(-D BASELINE "$2/Images.swift")
    out=.build/OldBench
else
    echo "usage: $0 [--v101 path/to/1.0.1/Sources]" >&2
    exit 1
fi
xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 -module-cache-path .build/Modules \
    "${inputs[@]}" Tools/Benchmark.swift -o "$out"
"$out"
