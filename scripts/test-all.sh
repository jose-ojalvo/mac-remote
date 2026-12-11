#!/bin/zsh
# Runs all the automated tests, one layer at a time (on a 16 GB Mac you don't want builds
# and simulators overlapping).
#
#   scripts/test-all.sh            # everything
#   scripts/test-all.sh server unit e2e ui   # only the layers you list
#
# Layers:
#   server  signaling server (Node, against wrangler dev)
#   unit    RemoteKit: protocol, signatures, invitations, control client and local WebRTC
#   e2e     real Mac agent (test mode) + local server + Swift test iPhone
#   ui      iPhone app in the simulator against that same agent
#
# Variables: MACREMOTE_SIMULATOR (default "iPhone 16"), E2E_FILTER and UI_FILTER (a single test),
# COVERAGE=1 (measure the coverage of both apps; report in build/coverage/apps.txt).
set -euo pipefail

ROOT=${0:A:h:h}
STEPS=("$@")
(( ${#STEPS} )) || STEPS=(server unit e2e ui)
for step in $STEPS; do
  [[ $step == (server|unit|e2e|ui) ]] || { print "Unknown layer: $step (use server, unit, e2e or ui)"; exit 2 }
done
RAN=0
SIMULATOR=${MACREMOTE_SIMULATOR:-iPhone 16}
PORT=8788
SERVER="http://127.0.0.1:$PORT"
WORK=$(mktemp -d -t macremote-tests)
AGENT_HOME="$WORK/agent"
DERIVED="$ROOT/build/DerivedData"
SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
COVERAGE=${COVERAGE:-0}
AGENT_PROFILE="$WORK/agent.profraw"
# An instrumented agent: it writes its coverage when the tests stop it.
AGENT_COVERAGE=()
(( COVERAGE )) && AGENT_COVERAGE=("OTHER_SWIFT_FLAGS=\$(inherited) -profile-generate -profile-coverage-mapping" "OTHER_LDFLAGS=\$(inherited) -fprofile-instr-generate")
AGENT_PID=""
WRANGLER_PID=""
FAILED=()

say() { print -P "\n%F{blue}== $1%f" }

cleanup() {
  [[ -n $AGENT_PID ]] && kill $AGENT_PID 2>/dev/null || true
  [[ -n $WRANGLER_PID ]] && kill -- -$WRANGLER_PID 2>/dev/null || true
  # wrangler isn't in its own process group: stop it (and its workerd) by what it runs.
  pkill -f "wrangler dev --port $PORT" 2>/dev/null || true
  pkill -f "$ROOT/signaling/node_modules/@cloudflare/workerd" 2>/dev/null || true
  pkill -f "sleep 3[12]\.25" 2>/dev/null || true
}
trap cleanup EXIT

wants() { (( ${STEPS[(Ie)$1]} )) }

run_step() {
  local name=$1; shift
  RAN=$((RAN + 1))
  if "$@"; then
    print -P "%F{green}✔ $name%f"
  else
    print -P "%F{red}✘ $name%f"
    FAILED+=$name
  fi
}

start_backend() {
  [[ -n $AGENT_PID ]] && return 0
  say "Building the Mac agent (Debug)"
  (cd "$ROOT" && xcodegen generate --quiet)
  xcodebuild -project "$ROOT/MacRemote.xcodeproj" -scheme MacRemoteAgent -configuration Debug \
    -derivedDataPath "$DERIVED" "${SIGNING[@]}" "${AGENT_COVERAGE[@]}" build -quiet

  say "Starting the signaling server at $SERVER"
  (cd "$ROOT/signaling" && exec npx --no-install wrangler dev --port $PORT --ip 127.0.0.1 >"$WORK/wrangler.log" 2>&1) &!
  WRANGLER_PID=$!
  for _ in {1..100}; do curl -sf "$SERVER/health" >/dev/null && break; sleep 0.3; done
  curl -sf "$SERVER/health" >/dev/null || { cat "$WORK/wrangler.log"; return 1 }

  say "Starting the agent in test mode ($AGENT_HOME)"
  mkdir -p "$AGENT_HOME"
  LLVM_PROFILE_FILE="$AGENT_PROFILE" MACREMOTE_TEST_HOME="$AGENT_HOME" MACREMOTE_TEST_SERVER="$SERVER" \
    "$DERIVED/Build/Products/Debug/Mac Remote.app/Contents/MacOS/Mac Remote" >"$WORK/agent.log" 2>&1 &
  AGENT_PID=$!
  for _ in {1..50}; do [[ -s "$AGENT_HOME/pairing-link.txt" ]] && break; sleep 0.2; done
  [[ -s "$AGENT_HOME/pairing-link.txt" ]] || { cat "$WORK/agent.log"; return 1 }
}

if wants server; then
  say "Signaling server"
  run_step server zsh -c "cd '$ROOT/signaling' && npm run typecheck --silent && npm test"
fi

if wants unit; then
  say "RemoteKit (unit tests and local WebRTC)"
  run_step unit zsh -c "cd '$ROOT/Packages/RemoteKit' && swift test --skip EndToEndTests"
  # The virtual microphone, loaded the way coreaudiod would but without installing it.
  say "Virtual microphone (audio driver)"
  run_step unit zsh -c "
    set -e
    D='$WORK/MacRemoteMic.driver'
    mkdir -p \$D/Contents/MacOS
    (cd '$ROOT' && xcodegen generate --quiet)
    cp '$ROOT/MicDriver/Info.plist' \$D/Contents/Info.plist
    plutil -replace CFBundleExecutable -string MacRemoteMic \$D/Contents/Info.plist
    clang -bundle -Wall -Wextra -Werror -O2 -framework CoreFoundation -framework CoreAudio '$ROOT/MicDriver/MacRemoteMic.c' -o \$D/Contents/MacOS/MacRemoteMic
    clang -Wall -Werror -framework CoreFoundation -framework CoreAudio '$ROOT/MicDriver/Tests/driver_test.c' -o '$WORK/driver_test'
    '$WORK/driver_test' \$D"
fi

if wants e2e; then
  start_backend
  say "End-to-end against the agent"
  run_step e2e env MACREMOTE_TEST_SIGNALING="$SERVER" MACREMOTE_TEST_HOME="$AGENT_HOME" \
    zsh -c "cd '$ROOT/Packages/RemoteKit' && swift test --filter \${E2E_FILTER:-EndToEndTests}"
fi

if wants ui; then
  start_backend
  # By id: with just the name, xcodebuild looks for the latest iOS version, which may not be installed.
  SIM_ID=$(xcrun simctl list devices available | sed -nE "s/^ +${SIMULATOR} \(([0-9A-F-]{36})\).*/\1/p" | head -1)
  [[ -n $SIM_ID ]] || { print "No simulator named \"$SIMULATOR\""; exit 1 }
  say "iPhone app in the simulator ($SIMULATOR, $SIM_ID)"
  # Grant the microphone permission up front: the iOS alert isn't part of the test.
  xcrun simctl boot "$SIM_ID" 2>/dev/null || true
  xcrun simctl privacy "$SIM_ID" grant microphone com.joseojalvo.macremote.ios 2>/dev/null || true
  run_step ui env TEST_RUNNER_MACREMOTE_TEST_HOME="$AGENT_HOME" \
    TEST_RUNNER_MACREMOTE_FILEVAULT="$(/usr/bin/fdesetup isactive 2>/dev/null || true)" \
    xcodebuild -project "$ROOT/MacRemote.xcodeproj" -scheme MacRemote -configuration Debug \
      -destination "platform=iOS Simulator,id=$SIM_ID" -derivedDataPath "$DERIVED" \
      "${SIGNING[@]}" ${UI_FILTER:+-only-testing:MacRemoteUITests/MacRemoteUITests/$UI_FILTER} \
      -enableCodeCoverage $( (( COVERAGE )) && print YES || print NO ) -resultBundlePath "$WORK/ui.xcresult" test -quiet
fi

if [[ -n $AGENT_PID ]]; then
  cp "$WORK/agent.log" "$ROOT/build/last-agent.log" 2>/dev/null || true
fi

if (( COVERAGE )); then
  say "Coverage of the apps"
  mkdir -p "$ROOT/build/coverage"
  REPORT="$ROOT/build/coverage/apps.txt"
  : > "$REPORT"
  if [[ -n $AGENT_PID ]]; then
    kill $AGENT_PID 2>/dev/null; wait $AGENT_PID 2>/dev/null || true; AGENT_PID=""
    # Debug builds keep the code in a separate dylib next to the launcher binary.
    AGENT_BIN="$DERIVED/Build/Products/Debug/Mac Remote.app/Contents/MacOS/Mac Remote.debug.dylib"
    [[ -f $AGENT_BIN ]] || AGENT_BIN="${AGENT_BIN%.debug.dylib}"
    if [[ -s $AGENT_PROFILE ]]; then
      xcrun llvm-profdata merge -sparse "$AGENT_PROFILE" -o "$WORK/agent.profdata"
      print "Mac agent (end-to-end + UI tests)" >> "$REPORT"
      xcrun llvm-cov report "$AGENT_BIN" -instr-profile "$WORK/agent.profdata" \
        -ignore-filename-regex='(Packages|Vendor|DerivedData)/' >> "$REPORT" || true
    fi
  fi
  if [[ -d "$WORK/ui.xcresult" ]]; then
    print "\niPhone app (UI tests)" >> "$REPORT"
    xcrun xccov view --report --only-targets "$WORK/ui.xcresult" >> "$REPORT" 2>/dev/null || true
    xcrun xccov view --report --files-for-target "Mac Remote.app" "$WORK/ui.xcresult" >> "$REPORT" 2>/dev/null || true
  fi
  cat "$REPORT"
fi

if (( RAN == 0 )); then
  print -P "\n%F{red}No tests were run.%f"
  exit 1
fi
if (( ${#FAILED} )); then
  print -P "\n%F{red}Failed: ${FAILED[*]}%f  (logs in $WORK)"
  exit 1
fi
print -P "\n%F{green}All green ($RAN layers).%f"
