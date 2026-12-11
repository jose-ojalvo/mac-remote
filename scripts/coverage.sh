#!/bin/zsh
# Test coverage of the shared core (RemoteKit), with a minimum that fails the run.
#
#   scripts/coverage.sh               # unit tests only
#   MIN_COVERAGE=70 scripts/coverage.sh
#
# Writes build/coverage/lcov.info (for Codecov / SonarCloud) and prints a per-file summary.
# The apps' coverage comes from their own test runs (xcodebuild -enableCodeCoverage YES).
set -euo pipefail

ROOT=${0:A:h:h}
MIN=${MIN_COVERAGE:-0}
OUT="$ROOT/build/coverage"
mkdir -p "$OUT"
cd "$ROOT/Packages/RemoteKit"

swift test --enable-code-coverage --skip EndToEndTests ${SWIFT_TEST_FLAGS:-}

CODECOV=$(dirname "$(swift test --show-codecov-path)")
PROFDATA="$CODECOV/default.profdata"
# One test bundle per test target (or a single one, depending on the SwiftPM build system).
OBJECTS=()
for bundle in "$CODECOV"/../*.xctest; do
  OBJECTS+=(-object "$bundle/Contents/MacOS/${${bundle:t}%.xctest}")
done
IGNORE='(\.build|Tests|Vendor)/'

xcrun llvm-cov report "${OBJECTS[@]}" -instr-profile "$PROFDATA" -ignore-filename-regex="$IGNORE" | tee "$OUT/summary.txt"
xcrun llvm-cov export "${OBJECTS[@]}" -instr-profile "$PROFDATA" -ignore-filename-regex="$IGNORE" -format=lcov > "$OUT/lcov.info"

TOTAL=$(awk '/^TOTAL/ { gsub("%", "", $10); print $10 }' "$OUT/summary.txt")
print "\nLine coverage: $TOTAL% (minimum $MIN%)"
if (( TOTAL < MIN )); then
  print -P "%F{red}Coverage below the minimum.%f"
  exit 1
fi
