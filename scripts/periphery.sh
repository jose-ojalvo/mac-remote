#!/bin/zsh
# Dead-code scan of both apps at once (Periphery), failing on any finding.
#
#   scripts/periphery.sh
#
# The shared package serves two apps: scanning one app alone reports the other app's API as unused.
# So both apps are built into one index (the Mac agent for macOS, the iPhone app for a generic iOS
# device, which compiles the code that actually ships) and scanned together with .periphery.yml.
set -euo pipefail

ROOT=${0:A:h:h}
DERIVED="$ROOT/build/periphery"
BUILD=(-project "$ROOT/MacRemote.xcodeproj" -configuration Debug -derivedDataPath "$DERIVED"
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=YES -quiet)

cd "$ROOT"
xcodegen generate --quiet
xcodebuild "${BUILD[@]}" -scheme MacRemoteAgent -destination platform=macOS build
xcodebuild "${BUILD[@]}" -scheme MacRemote -destination 'generic/platform=iOS' build-for-testing

periphery scan --skip-build --index-store-path "$DERIVED/Index.noindex/DataStore" --relative-results --strict
