#!/bin/zsh
# Downloads WebRTC.xcframework (official stasel/WebRTC build) and verifies its checksum.
set -euo pipefail
VERSION="158.0.0"
URL="https://github.com/stasel/WebRTC/releases/download/${VERSION}/WebRTC-M158.xcframework.zip"
CHECKSUM="dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912"
ROOT="${0:A:h:h}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL -o "$TMP/webrtc.zip" "$URL"
ACTUAL="$(shasum -a 256 "$TMP/webrtc.zip" | cut -d' ' -f1)"
[[ "$ACTUAL" == "$CHECKSUM" ]] || { echo "Checksum mismatch: $ACTUAL" >&2; exit 1; }
rm -rf "$ROOT/Vendor/WebRTC.xcframework"
mkdir -p "$ROOT/Vendor"
unzip -q "$TMP/webrtc.zip" -d "$ROOT/Vendor"
echo "WebRTC ${VERSION} ready in Vendor/WebRTC.xcframework"
