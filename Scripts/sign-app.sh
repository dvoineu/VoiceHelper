#!/bin/zsh
set -euo pipefail
APP="$1"
MODE="${VOICEHELPER_SIGNING_MODE:-dev}"
if [[ "$MODE" == release ]]; then
  exec python3 "${0:A:h}/release.py" sign "$APP"
fi
if [[ "$MODE" != dev ]]; then
  print -u2 "Unknown signing mode: $MODE"
  exit 1
fi
SIGN_ID="${VOICEHELPER_SIGN_ID:-}"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 'Apple Development' | sed -E 's/.*"(.*)"/\1/' || true)
fi
SIGN_ID="${SIGN_ID:--}"
print "    signing with: $SIGN_ID"
codesign --force --sign "$SIGN_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"
if [[ "$SIGN_ID" == "-" ]]; then
  print 'Note: ad-hoc signing; macOS may request permissions again after a rebuild.'
fi
