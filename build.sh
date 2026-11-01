#!/bin/zsh
# Build, stage, sign, and verify before replacing the previous application.
set -euo pipefail
cd "$(dirname "$0")"

SIGNING_MODE="${VOICEHELPER_SIGNING_MODE:-dev}"
APP_OUTPUT="${VOICEHELPER_APP_OUTPUT:-$PWD/build/VoiceHelper.app}"
if [[ "$SIGNING_MODE" == release ]]; then
  python3 Scripts/release.py check-signing
  if [[ -z "${VOICEHELPER_APP_OUTPUT:-}" || -z "${VOICEHELPER_VERSION:-}" || -z "${VOICEHELPER_BUILD_NUMBER:-}" || -e "$APP_OUTPUT" ]]; then
    print -u2 'Release needs a new isolated output path, version and build number; use Scripts/release.py.'
    exit 1
  fi
elif [[ "$SIGNING_MODE" != dev ]]; then
  print -u2 "Unknown signing mode: $SIGNING_MODE"
  exit 1
fi

MIN_MACOS=13.0
ARCH=$(uname -m)
WHISPER_BUILD=Vendor/whisper.cpp/build-macos13
GGML_NATIVE=ON
if [[ "$SIGNING_MODE" == release ]]; then
  GGML_NATIVE=OFF
fi
JOBS="${VOICEHELPER_BUILD_JOBS:-$(sysctl -n hw.ncpu)}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/ModuleCache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"

print '==> [1/4] whisper.cpp static libs (macOS 13+)'
WHISPER_REV=$(<whisper-revision.txt)
if [[ ! -d Vendor/whisper.cpp ]]; then
  git clone --no-checkout --depth 1 https://github.com/ggml-org/whisper.cpp.git Vendor/whisper.cpp
  git -C Vendor/whisper.cpp fetch --depth 1 origin "$WHISPER_REV"
  git -C Vendor/whisper.cpp checkout --detach "$WHISPER_REV"
fi
if [[ "$(git -C Vendor/whisper.cpp rev-parse HEAD)" != "$WHISPER_REV" ]]; then
  print -u2 "whisper.cpp revision mismatch; expected $WHISPER_REV (see whisper-revision.txt)"
  exit 1
fi
git -C Vendor/whisper.cpp diff --quiet HEAD -- include src ggml LICENSE
if ! command -v cmake >/dev/null 2>&1; then
  print -u2 'cmake is required (brew install cmake)'
  exit 1
fi
cmake -S Vendor/whisper.cpp -B "$WHISPER_BUILD" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_MACOS" \
  -DCMAKE_OSX_ARCHITECTURES="$ARCH" -DBUILD_SHARED_LIBS=OFF -DGGML_BLAS=OFF \
  -DGGML_NATIVE="$GGML_NATIVE" -DGGML_CPU_ARM_ARCH= \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF
cmake --build "$WHISPER_BUILD" --config Release -j "$JOBS"

print '==> [2/4] Swift release build'
SWIFT_ARGS=(-c release)
if [[ -n "${VOICEHELPER_SWIFT_SCRATCH:-}" ]]; then
  SWIFT_ARGS+=(--scratch-path "$VOICEHELPER_SWIFT_SCRATCH")
fi
if [[ "${VOICEHELPER_DISABLE_SWIFT_SANDBOX:-0}" == 1 ]]; then
  SWIFT_ARGS+=(--disable-sandbox)
fi
if [[ "${VOICEHELPER_NO_DEBUG_SYMBOLS:-0}" == 1 ]]; then
  SWIFT_ARGS+=(-debug-info-format none)
fi
swift build "${SWIFT_ARGS[@]}"
BIN_DIR=$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)

print '==> [3/4] app icon and staged bundle'
mkdir -p build
STAGE=$(mktemp -d "$PWD/build/.stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/VoiceHelper.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/VoiceHelper" "$APP/Contents/MacOS/VoiceHelper"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ "$SIGNING_MODE" == release ]]; then
  plutil -replace CFBundleShortVersionString -string "$VOICEHELPER_VERSION" "$APP/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$VOICEHELPER_BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
if [[ ! -f Resources/AppIcon.icns || Scripts/generate-icon.swift -nt Resources/AppIcon.icns ]]; then
  swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" Scripts/generate-icon.swift "$STAGE/AppIcon.iconset"
  iconutil -c icns "$STAGE/AppIcon.iconset" -o Resources/AppIcon.icns
  cp "$STAGE/AppIcon.iconset/icon_512x512@2x.png" Resources/AppIcon.png
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
VAD_SHA=$(shasum -a 256 Sources/VoiceHelper/Resources/SpeechDetection/silero-v6.2.0.bin)
if [[ "${VAD_SHA%% *}" != 2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987 ]]; then
  print -u2 'Speech detection model integrity check failed'
  exit 1
fi
cp -R Sources/VoiceHelper/Resources/SpeechDetection "$APP/Contents/Resources/SpeechDetection"
mkdir -p "$APP/Contents/Resources/ThirdPartyNotices"
cp Vendor/whisper.cpp/LICENSE "$APP/Contents/Resources/ThirdPartyNotices/whisper.cpp-LICENSE.txt"
for catalog in Sources/VoiceHelper/Resources/*.xcstrings; do
  xcrun xcstringstool compile "$catalog" --output-directory "$APP/Contents/Resources"
done
plutil -lint "$APP/Contents/Info.plist"

print '==> [4/4] sign, verify, and replace'
zsh Scripts/sign-app.sh "$APP"
PREVIOUS=''
OUTPUT_PARENT="${APP_OUTPUT:h}"
mkdir -p "$OUTPUT_PARENT"
if [[ -d "$APP_OUTPUT" ]]; then
  mkdir -p "$OUTPUT_PARENT/backups"
  PREVIOUS="$OUTPUT_PARENT/backups/VoiceHelper-$(date +%Y%m%d-%H%M%S).app"
  mv "$APP_OUTPUT" "$PREVIOUS"
fi
if ! mv "$APP" "$APP_OUTPUT"; then
  [[ -z "$PREVIOUS" ]] || mv "$PREVIOUS" "$APP_OUTPUT"
  exit 1
fi
print "Done: $APP_OUTPUT"
print "Run: open '$APP_OUTPUT'"
