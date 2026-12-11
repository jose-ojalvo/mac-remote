#!/bin/bash
# Gets Mac Remote ready for real-device testing:
#   1. Deploys the signaling server to Cloudflare (free plan) and tests it once deployed.
#   2. Builds the agent pointing at that server, installs it in /Applications and launches it.
#   3. Builds the iPhone app and installs it on the connected iPhone.
#
# Safe to re-run. Individual steps: scripts/deploy.sh server | mac | iphone
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
LOCAL=Config/Local.xcconfig
AGENT_ID=com.joseojalvo.macremote.agent
APP_DEST="/Applications/Mac Remote.app"
STEP=${1:-all}

say()  { printf '\n\033[1m▸ %s\033[0m\n' "$*"; }
fail() { printf '\n\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# Edits Local.xcconfig (not tracked by git): replaces or appends a KEY = value line.
set_local() {
    touch "$LOCAL"
    grep -v "^$1 *=" "$LOCAL" > "$LOCAL.tmp" || true
    echo "$1 = $2" >> "$LOCAL.tmp"
    mv "$LOCAL.tmp" "$LOCAL"
}

server_host() { sed -n 's/^MACREMOTE_SERVER_HOST *= *//p' "$LOCAL" 2>/dev/null | tail -1; }

deploy_server() {
    say "Signaling server (Cloudflare)"
    cd signaling
    [ -d node_modules ] || npm ci --ignore-scripts --silent
    if ! npx --no-install wrangler whoami 2>&1 | grep -q "associated with the email\|You are logged in"; then
        fail "You are not logged in to Cloudflare. Run this once:  cd signaling && npx --no-install wrangler login   and then run this script again."
    fi
    npm run --silent typecheck
    # Run under a real terminal (script) in case wrangler asks something, e.g. the workers.dev
    # subdomain the first time; the output also goes to the log so we can extract the URL.
    local log="$ROOT/build/deploy.log"
    mkdir -p "$ROOT/build"
    script -q "$log" npx --no-install wrangler deploy || fail "Deployment failed (details in build/deploy.log)."
    local url
    url=$(tr -d '\r' < "$log" | grep -oE 'https://[a-z0-9.-]+\.workers\.dev' | head -1)
    [ -n "$url" ] || fail "Couldn't find the *.workers.dev URL in the wrangler output."
    cd "$ROOT"
    set_local MACREMOTE_SERVER_HOST "${url#https://}"
    say "Testing the deployed server: $url"
    (cd signaling && SIGNALING_URL="$url" npm test 2>&1 | tail -12)
}

install_mac() {
    local host; host=$(server_host)
    [ -n "$host" ] || fail "No server configured. Run this first: scripts/deploy.sh server"
    say "Mac agent → https://$host"
    xcodegen generate --quiet
    # Sign with the team from Local.xcconfig: with the hardened runtime, macOS only loads
    # WebRTC.framework if it's signed by the same team as the app (ad hoc signing won't launch).
    local log=build/mac-build.log
    if ! xcodebuild -project MacRemote.xcodeproj -scheme MacRemoteAgent -configuration Release \
        -derivedDataPath build/release -allowProvisioningUpdates build >"$log" 2>&1; then
        grep -E "error:" "$log" | head -5
        fail "The agent failed to build (details in $log). Is your Apple ID added in Xcode → Settings → Accounts?"
    fi
    local built="build/release/Build/Products/Release/Mac Remote.app"
    [ -d "$built" ] || fail "Can't find $built"
    osascript -e "tell application id \"$AGENT_ID\" to quit" 2>/dev/null || true
    pkill -f "Mac Remote.app/Contents/MacOS" 2>/dev/null || true
    sleep 1
    rm -rf "$APP_DEST"
    cp -R "$built" "$APP_DEST"
    # If another server was left saved in settings (local testing), the deployed one wins.
    defaults write "$AGENT_ID" signalingServer "https://$host"
    codesign --verify --deep --strict "$APP_DEST" || fail "The agent's code signature is invalid."
    open "$APP_DEST"
    sleep 3
    pgrep -f "Mac Remote.app/Contents/MacOS" >/dev/null \
        || fail "The agent quit on launch. Check ~/Library/Logs/DiagnosticReports/Mac Remote-*.ips"
    echo "Installed in $APP_DEST and running (icon in the menu bar)."
}

install_iphone() {
    say "iPhone app"
    local device
    device=$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /available|connected/ {for(i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i}' | head -1)
    [ -n "$device" ] || fail "No iPhone found. Connect it by cable (or on the same Wi-Fi), unlock it and accept \"Trust\"."
    xcodegen generate --quiet
    local log=build/iphone-build.log
    if ! xcodebuild -project MacRemote.xcodeproj -scheme MacRemote -configuration Release \
        -destination "id=$device" -derivedDataPath build/device -allowProvisioningUpdates build >"$log" 2>&1; then
        if grep -q "No Accounts" "$log"; then
            fail "Xcode doesn't have your Apple ID. Open Xcode → Settings → Accounts → \"+\" → Apple ID, then run again: scripts/deploy.sh iphone"
        fi
        grep -E "error:" "$log" | head -5
        fail "The iPhone app failed to build (details in $log)."
    fi
    local app="build/device/Build/Products/Release-iphoneos/Mac Remote.app"
    xcrun devicectl device install app --device "$device" "$app" >/dev/null
    echo "Installed on the iPhone."
    if ! xcrun devicectl device process launch --device "$device" com.joseojalvo.macremote.ios >/dev/null 2>&1; then
        echo "Couldn't launch it: on the iPhone go to Settings → General → VPN & Device Management → your Apple ID → Trust, then open it manually."
    fi
    echo "With a free Apple account the app expires after 7 days: run \"scripts/deploy.sh iphone\" again."
}

case "$STEP" in
    server) deploy_server ;;
    mac)    install_mac ;;
    iphone) install_iphone ;;
    all)    deploy_server; install_mac; install_iphone ;;
    *)      fail "Usage: scripts/deploy.sh [server|mac|iphone]" ;;
esac
say "Done"
