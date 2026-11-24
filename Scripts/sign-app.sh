#!/bin/zsh
set -euo pipefail
APP="$1"
MODE="${VOICEHELPER_SIGNING_MODE:-dev}"
if [[ "$MODE" == release ]]; then
  exec python3 "${0:A:h}/release.py" sign "$APP"
fi
if [[ "$MODE" == local-release ]]; then
  exec python3 "${0:A:h}/release.py" sign-local "$APP"
fi
if [[ "$MODE" != dev ]]; then
  print -u2 "Unknown signing mode: $MODE"
  exit 1
fi
PLIST="$APP/Contents/Info.plist"
if [[ ! -f "$PLIST" ]]; then
  print -u2 "Missing Info.plist in $APP"
  exit 1
fi
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST" 2>/dev/null || true)
if [[ -z "$BUNDLE_ID" || "$BUNDLE_ID" == "dev.voicehelper.VoiceHelper" ]]; then
  print -u2 "Refusing dev/ad-hoc signing for production bundle identifier (${BUNDLE_ID:-missing}); use dev.voicehelper.VoiceHelper.dev or VOICEHELPER_SIGNING_MODE=local-release."
  exit 1
fi
SIGN_ID="${VOICEHELPER_SIGN_ID:-}"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 'Apple Development' | sed -E 's/.*"(.*)"/\1/' || true)
fi
SIGN_ID="${SIGN_ID:--}"
print "    signing with: $SIGN_ID"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE/Versions/B/Updater.app" ]]; then
  codesign --force --sign "$SIGN_ID" "$SPARKLE/Versions/B/Updater.app"
fi
if [[ -f "$SPARKLE/Versions/B/Autoupdate" ]]; then
  codesign --force --sign "$SIGN_ID" "$SPARKLE/Versions/B/Autoupdate"
fi
if [[ -d "$SPARKLE" ]]; then
  codesign --force --sign "$SIGN_ID" "$SPARKLE"
fi
LLAMA_HELPER="$APP/Contents/Helpers/frazia-llama-server"
if [[ -f "$LLAMA_HELPER" ]]; then
  codesign --force --sign "$SIGN_ID" "$LLAMA_HELPER"
fi
for bundle in "$APP"/Contents/Resources/*.bundle(N); do
  codesign --force --sign "$SIGN_ID" "$bundle"
done
codesign --force --sign "$SIGN_ID" "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"
if [[ "$SIGN_ID" == "-" ]]; then
  print 'Note: ad-hoc signing; macOS may request permissions again after a rebuild.'
fi
