#!/bin/zsh
# THROWAWAY, Issue #94. Local insertion-only probe, never a store/release artifact.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
OUT="$ROOT/build/sandbox-insertion-prototype"
APP="$OUT/VoiceHelper Sandbox Probe.app"
SIGN_ID="${VOICEHELPER_PROBE_SIGN_ID:-}"
if [[ -z "$SIGN_ID" ]]; then
  print -u2 'Set VOICEHELPER_PROBE_SIGN_ID to a stable local signing identity. No silent ad-hoc fallback.'
  exit 1
fi
mkdir -p "$OUT" "$ROOT/.build/ModuleCache"
STAGE=$(mktemp -d "$OUT/.stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
BUNDLE="$STAGE/VoiceHelper Sandbox Probe.app"
mkdir -p "$BUNDLE/Contents/MacOS"
swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "$ROOT/.build/ModuleCache" \
  Prototypes/SandboxInsertion/main.swift -o "$BUNDLE/Contents/MacOS/SandboxInsertionProbe"
cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.voicehelper.SandboxInsertionProbe</string>
<key>CFBundleName</key><string>VoiceHelper Sandbox Probe</string>
<key>CFBundleExecutable</key><string>SandboxInsertionProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
plutil -lint "$BUNDLE/Contents/Info.plist" Prototypes/SandboxInsertion/Probe.entitlements
codesign --force --options runtime --sign "$SIGN_ID" \
  --entitlements Prototypes/SandboxInsertion/Probe.entitlements "$BUNDLE"
codesign --verify --strict --verbose=2 "$BUNDLE"
if [[ -d "$APP" ]]; then
  print -u2 "Probe app already exists at $APP. Quit it and move it aside before rebuilding."
  exit 1
fi
mv "$BUNDLE" "$APP"
print "Built: $APP"
codesign -d --entitlements - "$APP"
