#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/Modules
xcrun swiftc -swift-version 5 -parse-as-library -D TESTS -target arm64-apple-macosx15.0 -module-cache-path .build/Modules Sources/*.swift Tests/*.swift -o .build/Tests
.build/Tests
