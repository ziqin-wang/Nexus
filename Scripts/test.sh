#!/bin/bash
# Runs the Swift Testing suite. With full Xcode, `swift test` works directly; Command Line Tools
# builds the test bundle fine but SwiftPM's helper does not execute Swift Testing, so this script
# loads the bundle with a tiny runner instead.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --build-tests
CLT="/Library/Developer/CommandLineTools/Library/Developer"
if [ -d "/Applications/Xcode.app" ] && xcode-select -p | grep -q Xcode.app; then
  exec swift test "$@"
fi
RUNNER=".build/nexus-test-runner"
if [ ! -x "$RUNNER" ] || [ Scripts/TestRunner/main.swift -nt "$RUNNER" ]; then
  swiftc -O -parse-as-library -F "$CLT/Frameworks" -framework Testing \
    -Xlinker -rpath -Xlinker "$CLT/Frameworks" -Xlinker -rpath -Xlinker "$CLT/usr/lib" \
    Scripts/TestRunner/main.swift -o "$RUNNER"
fi
BUNDLE="$(swift build --show-bin-path)/NexusPackageTests.xctest/Contents/MacOS/NexusPackageTests"
exec "$RUNNER" "$BUNDLE" "$@"
