#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$PWD/.build/replay16"
mkdir -p "$work/Modules"
export TMPDIR="$work"

run_replay() {
    local label="$1" src="$2"
    local core="$work/Matcher-$label.swift"
    # Keep the production matcher and strip, excluding display capture and HUD code.
    awk '
        BEGIN { print "import simd\nimport AppKit" }
        /^struct ScrollSignature |^final class ScrollStrip / { emit = 1; count++ }
        emit { print }
        /^}/ { emit = 0 }
        END { if (count != 2 || emit) exit 1 }
    ' "$src/Scroll.swift" > "$core"
    xcrun swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx15.0 \
        -module-cache-path "$work/Modules" "$src/Localization.swift" "$src/Images.swift" \
        "$core" Tools/ScrollReplay.swift -o "$work/Replay-$label"
    echo "=== $label ==="
    "$work/Replay-$label"
}

if [[ "$#" == 2 && "$1" == --v150 ]]; then
    run_replay v150 "$2"
elif [[ "$#" != 0 ]]; then
    echo "usage: $0 [--v150 path/to/1.5.0/Sources]" >&2
    exit 1
fi
run_replay current Sources
