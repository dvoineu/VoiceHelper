#!/bin/zsh
# Build, stage, sign, and verify before replacing the previous application.
set -euo pipefail
cd "$(dirname "$0")"

SIGNING_MODE="${VOICEHELPER_SIGNING_MODE:-dev}"
if [[ "$SIGNING_MODE" == dev ]]; then
  DEFAULT_APP_OUTPUT="$PWD/build/Frazia Dev.app"
else
  DEFAULT_APP_OUTPUT="$PWD/build/Frazia.app"
fi
APP_OUTPUT="${VOICEHELPER_APP_OUTPUT:-$DEFAULT_APP_OUTPUT}"
if [[ "$SIGNING_MODE" == release ]]; then
  if [[ -n "${VOICEHELPER_SPARKLE_PUBLIC_KEY:-}" || -n "${VOICEHELPER_SPARKLE_FEED_URL:-}" ]]; then
    print -u2 'Release builds refuse Sparkle public key or feed URL overrides.'
    exit 1
  fi
  python3 Scripts/release.py check-signing
  if [[ -z "${VOICEHELPER_APP_OUTPUT:-}" || -z "${VOICEHELPER_VERSION:-}" || -z "${VOICEHELPER_BUILD_NUMBER:-}" || -e "$APP_OUTPUT" ]]; then
    print -u2 'Release needs a new isolated output path, version and build number; use Scripts/release.py.'
    exit 1
  fi
elif [[ "$SIGNING_MODE" == local-release ]]; then
  python3 Scripts/release.py check-local-signing
elif [[ "$SIGNING_MODE" == dev ]]; then
  RESOLVED_OUTPUT="${APP_OUTPUT:A}"
  if [[ "$RESOLVED_OUTPUT" == "/Applications/Frazia.app" || "$RESOLVED_OUTPUT" == "${HOME:A}/Applications/Frazia.app" ]]; then
    print -u2 'Refusing to overwrite Frazia.app in Applications with a dev build; use VOICEHELPER_SIGNING_MODE=local-release or Frazia Dev.app.'
    exit 1
  fi
else
  print -u2 "Unknown signing mode: $SIGNING_MODE"
  exit 1
fi

MIN_MACOS=15.0
ARCH=$(uname -m)
WHISPER_BUILD=Vendor/whisper.cpp/build-macos15
LLAMA_BUILD=Vendor/llama.cpp/build-macos15
GGML_NATIVE=ON
if [[ "$SIGNING_MODE" == release ]]; then
  GGML_NATIVE=OFF
fi
JOBS="${VOICEHELPER_BUILD_JOBS:-$(sysctl -n hw.ncpu)}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/ModuleCache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$CLANG_MODULE_CACHE_PATH}"

if ! command -v cmake >/dev/null 2>&1; then
  print -u2 'cmake is required (brew install cmake)'
  exit 1
fi

print '==> [1/5] whisper.cpp static libs (macOS 15+)'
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
cmake -S Vendor/whisper.cpp -B "$WHISPER_BUILD" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_MACOS" \
  -DCMAKE_OSX_ARCHITECTURES="$ARCH" -DBUILD_SHARED_LIBS=OFF -DGGML_BLAS=OFF \
  -DGGML_NATIVE="$GGML_NATIVE" -DGGML_CPU_ARM_ARCH= \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF
cmake --build "$WHISPER_BUILD" --config Release -j "$JOBS"

print '==> [2/5] llama.cpp native server for Gemma 4 Audio (macOS 15+)'
LLAMA_REV=$(<llama-revision.txt)
if [[ ! -d Vendor/llama.cpp ]]; then
  git clone --no-checkout --depth 1 https://github.com/ggml-org/llama.cpp.git Vendor/llama.cpp
  git -C Vendor/llama.cpp fetch --depth 1 origin "$LLAMA_REV"
  git -C Vendor/llama.cpp checkout --detach "$LLAMA_REV"
fi
if [[ "$(git -C Vendor/llama.cpp rev-parse HEAD)" != "$LLAMA_REV" ]]; then
  print -u2 "llama.cpp revision mismatch; expected $LLAMA_REV (see llama-revision.txt)"
  exit 1
fi
# Frazia runs the server with --no-webui. Remove the old generated dist so
# llama.cpp cannot fall back to embedding it after provisioning is disabled.
rm -rf -- "$LLAMA_BUILD/ui/apps/chat/dist"
cmake -S Vendor/llama.cpp -B "$LLAMA_BUILD" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_MACOS" \
  -DCMAKE_OSX_ARCHITECTURES="$ARCH" -DBUILD_SHARED_LIBS=OFF -DGGML_BLAS=OFF \
  -DGGML_NATIVE="$GGML_NATIVE" \
  -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_TOOLS=ON -DLLAMA_BUILD_SERVER=ON \
  -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
  -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF
cmake --build "$LLAMA_BUILD" --target llama-server --config Release -j "$JOBS"

print '==> [3/5] Xcode release build (Swift + MLX Metal shaders)'
XCODE_DERIVED="${VOICEHELPER_XCODE_DERIVED:-${VOICEHELPER_SWIFT_SCRATCH:-$PWD/.build/xcode-release}}"
XCODE_EXTRA_ARGS=()
if [[ "$SIGNING_MODE" == dev ]]; then
  XCODE_EXTRA_ARGS+=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) FRAZIA_DEV_BENCHMARK")
fi
xcodebuild build \
  -scheme Frazia \
  -configuration Release \
  -destination "platform=macOS,arch=$ARCH" \
  -derivedDataPath "$XCODE_DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  ONLY_ACTIVE_ARCH=YES \
  "${XCODE_EXTRA_ARGS[@]}"
BIN_DIR="$XCODE_DERIVED/Build/Products/Release"

print '==> [4/5] app icon and staged bundle'
mkdir -p build
STAGE=$(mktemp -d "$PWD/build/.stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/${APP_OUTPUT:t}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN_DIR/Frazia" "$APP/Contents/MacOS/Frazia"
cp "$LLAMA_BUILD/bin/llama-server" "$APP/Contents/Helpers/frazia-llama-server"
chmod +x "$APP/Contents/Helpers/frazia-llama-server"

# Copy SwiftPM resource bundles (including MLX's compiled Metal shader library).
for bundle in "$BIN_DIR"/*.bundle(N); do
  [[ "${bundle:t}" == "Frazia_Frazia.bundle" ]] && continue
  ditto "$bundle" "$APP/Contents/Resources/${bundle:t}"
done
if [[ ! -f "$APP/Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]]; then
  print -u2 'Missing MLX Metal shader library (mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib).'
  exit 1
fi

SPARKLE_FRAMEWORK="$BIN_DIR/Sparkle.framework"
if [[ ! -d "$SPARKLE_FRAMEWORK" ]]; then
  for candidate in "$XCODE_DERIVED"/SourcePackages/artifacts/*/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework(N) \
                   "$PWD"/.build/artifacts/*/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework(N); do
    if [[ -d "$candidate" ]]; then
      SPARKLE_FRAMEWORK="$candidate"
      break
    fi
  done
fi
if [[ ! -d "$SPARKLE_FRAMEWORK" ]]; then
  print -u2 'Missing Sparkle.framework in Xcode build products.'
  exit 1
fi
ditto "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/XPCServices" \
       "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"

SPARKLE_LICENSE=''
for candidate in "$BIN_DIR/Sparkle-LICENSE.txt" \
                 "$XCODE_DERIVED"/SourcePackages/artifacts/*/Sparkle/LICENSE(N) \
                 "$PWD"/.build/artifacts/*/Sparkle/LICENSE(N); do
  if [[ -f "$candidate" ]]; then
    SPARKLE_LICENSE="$candidate"
    break
  fi
done
if [[ -z "$SPARKLE_LICENSE" || ! -f "$SPARKLE_LICENSE" ]]; then
  print -u2 'Missing Sparkle LICENSE file.'
  exit 1
fi

cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ "$SIGNING_MODE" == dev ]]; then
  plutil -replace CFBundleIdentifier -string 'dev.voicehelper.VoiceHelper.dev' "$APP/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string 'Frazia Dev' "$APP/Contents/Info.plist"
  plutil -replace CFBundleName -string 'Frazia Dev' "$APP/Contents/Info.plist"
  plutil -replace CFBundleURLTypes.0.CFBundleURLName -string 'dev.voicehelper.frazia.dev.analytics' "$APP/Contents/Info.plist"
  plutil -replace CFBundleURLTypes.0.CFBundleURLSchemes -json '["frazia-dev"]' "$APP/Contents/Info.plist"
  plutil -replace SUEnableAutomaticChecks -bool false "$APP/Contents/Info.plist"
elif [[ "$SIGNING_MODE" == local-release ]]; then
  if [[ -n "${VOICEHELPER_SPARKLE_PUBLIC_KEY:-}" ]]; then
    plutil -replace SUPublicEDKey -string "$VOICEHELPER_SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"
  fi
  if [[ -n "${VOICEHELPER_SPARKLE_FEED_URL:-}" ]]; then
    plutil -replace SUFeedURL -string "$VOICEHELPER_SPARKLE_FEED_URL" "$APP/Contents/Info.plist"
  fi
fi
if [[ -n "${VOICEHELPER_VERSION:-}" ]]; then
  plutil -replace CFBundleShortVersionString -string "$VOICEHELPER_VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${VOICEHELPER_BUILD_NUMBER:-}" ]]; then
  plutil -replace CFBundleVersion -string "$VOICEHELPER_BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
if [[ ! -f Resources/AppIcon.icns || Scripts/generate-icon.swift -nt Resources/AppIcon.icns ]]; then
  swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" Scripts/generate-icon.swift "$STAGE/AppIcon.iconset"
  iconutil -c icns "$STAGE/AppIcon.iconset" -o Resources/AppIcon.icns
  cp "$STAGE/AppIcon.iconset/icon_512x512@2x.png" Resources/AppIcon.png
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
VAD_SHA=$(shasum -a 256 Sources/Frazia/Resources/SpeechDetection/silero-v6.2.0.bin)
if [[ "${VAD_SHA%% *}" != 2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987 ]]; then
  print -u2 'Speech detection model integrity check failed'
  exit 1
fi
cp -R Sources/Frazia/Resources/SpeechDetection "$APP/Contents/Resources/SpeechDetection"
mkdir -p "$APP/Contents/Resources/ThirdPartyNotices"
cp Vendor/whisper.cpp/LICENSE "$APP/Contents/Resources/ThirdPartyNotices/whisper.cpp-LICENSE.txt"
cp Vendor/llama.cpp/LICENSE "$APP/Contents/Resources/ThirdPartyNotices/llama.cpp-LICENSE.txt"
cp "$SPARKLE_LICENSE" "$APP/Contents/Resources/ThirdPartyNotices/Sparkle-LICENSE.txt"
for catalog in Sources/Frazia/Resources/*.xcstrings; do
  xcrun xcstringstool compile "$catalog" --output-directory "$APP/Contents/Resources"
done
plutil -lint "$APP/Contents/Info.plist"

print '==> [5/5] sign, verify, and replace'
zsh Scripts/sign-app.sh "$APP"
PREVIOUS_STAGE=''
OUTPUT_PARENT="${APP_OUTPUT:h}"
mkdir -p "$OUTPUT_PARENT"
if [[ -d "$APP_OUTPUT" ]]; then
  mkdir -p "$STAGE/previous"
  PREVIOUS_STAGE="$STAGE/previous/${APP_OUTPUT:t}"
  mv "$APP_OUTPUT" "$PREVIOUS_STAGE"
fi
if ! mv "$APP" "$APP_OUTPUT"; then
  [[ -z "$PREVIOUS_STAGE" ]] || mv "$PREVIOUS_STAGE" "$APP_OUTPUT"
  exit 1
fi
if [[ -n "$PREVIOUS_STAGE" ]]; then
  mkdir -p "$OUTPUT_PARENT/backups"
  BACKUP_ARCHIVE="$OUTPUT_PARENT/backups/${APP_OUTPUT:t:r}-$(date +%Y%m%d-%H%M%S).app.zip"
  ditto -c -k --sequesterRsrc --keepParent "$PREVIOUS_STAGE" "$BACKUP_ARCHIVE"
  rm -rf "$PREVIOUS_STAGE"
fi
print "Done: $APP_OUTPUT"
print "Run: open '$APP_OUTPUT'"
