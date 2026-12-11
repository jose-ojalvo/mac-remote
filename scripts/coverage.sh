#!/bin/zsh
# Unit-test coverage of the whole package: the shared core (RemoteKit, RemoteKitRTC) and both apps'
# cores (AgentCore, PhoneCore), with a minimum that fails the run. Every module must reach it.
#
#   scripts/coverage.sh               # unit tests only (no end-to-end)
#   MIN_COVERAGE=80 scripts/coverage.sh
#
# Writes build/coverage/lcov.info (for Codecov / SonarCloud) and prints per-file and per-module summaries.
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

# Lines per module (the first folder of each file): columns 8 and 9 are lines and missed lines.
awk 'NF > 9 && $1 ~ /\// { split($1, path, "/"); lines[path[1]] += $8; missed[path[1]] += $9 }
     END { for (m in lines) printf "%s %.2f\n", m, 100 * (lines[m] - missed[m]) / lines[m] }' \
  "$OUT/summary.txt" | sort > "$OUT/modules.txt"
TOTAL=$(awk '/^TOTAL/ { gsub("%", "", $10); print $10 }' "$OUT/summary.txt")
print "\nLine coverage per module:"
FAILED=0
while read -r module percent; do
  print "  $module: $percent%"
  if (( percent < MIN )); then FAILED=1; fi
done < "$OUT/modules.txt"
print "Line coverage: $TOTAL% (minimum $MIN% overall and per module)"
if (( FAILED || TOTAL < MIN )); then
  print -P "%F{red}Coverage below the minimum.%f"
  exit 1
fi
