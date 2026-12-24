# Frazia Development Guide

This guide covers building Frazia from source, understanding the codebase, running automated tests and hardware diagnostics, and technical implementation details.

> Looking for end-user installation and usage instructions? See the main [README](../README.md).

---

## Prerequisites

- **macOS 15 Sequoia or later** on **Apple Silicon (M1–M5)**
- **Xcode** with the **Swift 6.2** toolchain
- **CMake** (`brew install cmake`)

---

## Building & Running Locally

```bash
git clone https://github.com/dvoineu/VoiceHelper.git
cd VoiceHelper
./build.sh
open 'build/Frazia Dev.app'
```

### What `./build.sh` Does

1. Checks out pinned commits of `Vendor/whisper.cpp` (see [`whisper-revision.txt`](../whisper-revision.txt)) and `Vendor/llama.cpp` (see [`llama-revision.txt`](../llama-revision.txt)) and builds static libraries / `llama-server` with embedded Metal shaders.
2. Builds the Swift 6.2 + MLX target via `xcodebuild`.
3. Packages an isolated **`build/Frazia Dev.app`** (`dev.voicehelper.VoiceHelper.dev`):
   - Uses its own Keychain namespace and storage directory (`~/Library/Application Support/VoiceHelper-Dev/Dictations/`).
   - Shares downloaded local models under `~/Library/Application Support/VoiceHelper/Models/`.
   - **Never** overwrites `/Applications/Frazia.app` or resets production Accessibility permissions.
   - Disables PostHog analytics.

To test a locally signed production bundle with your own Apple Developer ID certificate:

```bash
VOICEHELPER_SIGNING_MODE=local-release ./build.sh
```

The official signed and Apple-notarized release workflow is documented in [docs/direct-release.md](direct-release.md). Website deployment is documented in [docs/github-pages.md](github-pages.md).

---

## Running Tests & Diagnostics

```bash
swift build --build-tests -c debug             # Build the XCTest bundle
python3 -B Scripts/run-tests.py                # Run XCTest with a 10-minute timeout
python3 -B Tests/test_driver_test.py           # Exercise the external timeout and stack capture
python3 Tests/packaging_test.py                # Bundle staging, signing & safe replacement
python3 Tests/site_test.py                     # Website SEO, i18n, assets & Sparkle appcast checks
node Tests/site_analytics_test.mjs             # Website analytics contract tests
```

The driver prints the path to a private directory with stdout and stderr. A timeout returns 124
and saves the process list for the test group and a stack sample when macOS permits it.
Use `--artifacts <directory>` to place the run directory under an existing CI artifacts directory.
Keep raw logs local or review them for sensitive information before sharing.

Use the same configuration for the build and the driver. For Release, build with
`swift build --build-tests -c release -Xswiftc -enable-testing` and pass `-c release` to the driver.
For a long resource soak, raise `--timeout` above the planned duration. For a quick local check,
`swift test` also works without the external watchdog.

```bash
VH_HTTP_STRESS=1 python3 -B Scripts/run-tests.py --filter FraziaTests.HTTPStreamingIntegrationTests --timeout 90
VH_HTTP_BENCH=1 python3 -B Scripts/run-tests.py -c release --filter FraziaTests.HTTPStreamingIntegrationTests/testLocalUploadLatency
VH_HTTP_BENCH=1 python3 -B Scripts/run-tests.py -c release --filter FraziaTests.MultipartAudioTests/testTenMinuteMultipartThroughput
VH_SESSION_BENCH=1 python3 -B Scripts/run-tests.py -c release --filter FraziaTests.DictationSessionPerformanceTests
```

### Local Website Preview

```bash
python3 -m http.server -d site 8080
```

### Diagnostic Launch Flags

Run against `build/Frazia Dev.app/Contents/MacOS/Frazia` (never mutates user settings during diagnostic tests):

| Flag | Purpose |
| --- | --- |
| `--onboarding` | Open the 3-step guided setup wizard from the beginning |
| `--settings` | Open Settings directly |
| `--list-audio-inputs` | Print detected CoreAudio input devices, sample rates, and channels |
| `--record-test` | 350 ms RAM-only microphone capture smoke test (audio discarded immediately) |
| `--transcribe-test Vendor/whisper.cpp/samples/jfk.wav local --model tiny` | Offline transcription & Metal teardown smoke test (requires downloaded Tiny model) |

---

## Architecture & Project Layout

```text
Sources/Frazia/
├── FraziaApp.swift                    Menu bar status item, windows & launch coordinator
├── AppState.swift                     Dictation lifecycle: hotkey → capture → ASR → insert
├── HotkeyManager.swift                Global hotkeys (Carbon RegisterEventHotKey)
├── AudioCaptureEngine.swift           Direct input-only CoreAudio AUHAL capture
├── AudioDeviceManager.swift           Smart Auto mic selection & interruption handling
├── SpeechDetector.swift               Built-in Silero VAD 6.2.0 (CPU, offline)
├── LocalTranscriptionPipeline.swift   4 hardware-aware modes, VAD chunking & 8 GB eviction
├── WhisperLocalTranscriber.swift      Local whisper.cpp C API (Metal / CPU)
├── MLXAudioASREngine.swift            Native Apple Silicon Qwen3-ASR via MLX Swift
├── LlamaAudioEngine.swift             Bundled llama.cpp server for Gemma 4 Audio
├── MLXTextPostProcessor.swift         On-device MLX text cleanup & cross-checking
├── DeepgramStream.swift               Live WebSocket streaming (/v1/listen)
├── OpenAITranscriber.swift            Streaming multipart WAV client (/audio/transcriptions)
├── TextInjector.swift                 Paste (⌘V), Accessibility, & paced Unicode typing
├── InsertionTarget.swift              Focus/window/caret verification & Electron recovery
├── HUDPanel.swift                     Non-activating floating overlay near cursor
├── OnboardingView.swift               3-step onboarding & animated Accessibility guide
├── PermissionGuideCoordinator.swift   Guided System Settings card & draggable app pill
├── SettingsView.swift                 Native macOS sidebar Settings UI
├── DictationsView.swift               Searchable History UI with recovery actions
├── ModelCatalog.swift / ModelStore    Pinned Hugging Face downloads with SHA-256 verification
├── SessionStore.swift                 RAM-only default + optional AES-GCM encrypted History
├── KeychainStore.swift                macOS Keychain storage for cloud & encryption keys
├── UpdateController.swift             Sparkle 2 updater with Ed25519 + Developer ID checks
└── AnalyticsClient.swift              Bounded offline queue for explicit PostHog events

Vendor/
├── whisper.cpp/                       Pinned C/C++ Whisper engine (Metal)
└── llama.cpp/                         Pinned C/C++ llama-server for Gemma 4 Audio

site/                                  Official bilingual website & video guides (GitHub Pages)
Scripts/                               Release, signing, icon generation & benchmark scripts
Tests/                                 Swift, Python & Node.js test suites
docs/                                  Release notes, analytics contract & validation reports
```

---

## On-Device Recognition Pipelines

| Mode | Min RAM | Apple Silicon (16 GB+) | Apple Silicon (8 GB) |
| --- | --- | --- | --- |
| **Ultra-fast** | 8 GB | Whisper `Large v3 Turbo` (`whisper.cpp`) | Whisper `Small` (`whisper.cpp`) |
| **Standard** | 8 GB | Whisper `Large v3 Turbo` + `Qwen 3.5 4B` MLX polish | Whisper `Large v3 Turbo` solo |
| **High accuracy** | 8 GB | Whisper `Large v3 Turbo` + `Gemma 4 E4B` MLX polish | Whisper `Large v3 Turbo` + `Qwen 3.5 4B` MLX (sequential memory eviction) |
| **Maximum accuracy** | 16 GB+ | Whisper `Large v3 Turbo` + `Gemma 4 E2B Audio` (`llama.cpp`) → `Gemma 4 E4B` MLX cross-check | Requires 16 GB+ RAM |

- All local models pull from immutable pinned Hugging Face commit SHAs with size and SHA-256 verification (`ModelCatalog.swift`).
- Idle local models unload automatically after **5 minutes** or under macOS memory pressure.
- Multi-minute dictations are split on natural pauses via offline **Silero VAD 6.2.0** (with a 28-second ceiling per Gemma 4 Audio chunk) strictly in memory.

---

## Technical Limits, Safety & Reliability

### Timeouts & Cancellation

Cancellation immediately frees the active session; late responses never insert text or affect the next dictation.

| Stage | Limit |
| --- | --- |
| HTTP connect (until first sent bytes / response) | `15 s` |
| HTTP stalled upload/download progress | `30 s` |
| HTTP total request | `120 s` |
| Deepgram WebSocket connect / stall | `15 s` / `30 s` |
| Deepgram streaming session / post-stop finalization | `30 min` / `5 s` |
| Local model queue, load & inference | `180 s` |
| Native worker graceful drain on quit | `3 s` (followed by `_exit` fallback) |

- **No silent paid retries:** on cloud failure, audio remains in **History** for explicit manual retry (**Recognize Again…**).
- **Streaming uploads** — URLSession reads multipart WAV data on demand. Each read encodes up to `32 KiB` directly into the caller's buffer without temporary audio files. The response cap is `1 MiB`. Deepgram buffers at most `512 KiB` / `128` unacknowledged chunks.

### Recording & Storage Budgets

- **Max dictation length:** `10 minutes` (`9,600,000` mono Float32 samples, `38.4 MB` PCM). At the limit, recording stops cleanly and keeps captured audio in History for manual recognition.
- **RAM recovery reservation:** up to `19.2 MB` reserved within a `64 MiB` in-memory recovery budget before starting capture.
- **Encrypted History quotas (when enabled):** `256 MiB` total disk usage, `64 MiB` audio per dictation, `200` sessions. Encrypted with **AES-GCM** using a macOS Keychain key; files are `0700`/`0600` and excluded from backups. Existing non-expired sessions are never silently evicted.

### Audio, Insertion & Updates

- **CoreAudio `AUHAL` capture:** direct input-only backend avoids creating macOS Aggregate Devices, `coreaudiod` CPU spikes, and Bluetooth headset stalls alongside virtual drivers (Teams, Zoom, BlackHole).
- **Target & Electron recovery:** tracks app, AX element, window, document ID, and selection; enables `AXManualAccessibility` for VS Code/Electron editors when needed, and stops insertion on focus change or secure/password inputs. Optional **Verify inserted text** reads only the inserted range (up to `64 KiB`).
- **Update verification:** Sparkle 2 updates require **both** valid Ed25519 signature (`SUPublicEDKey`) **and** strict `SecStaticCodeCheckValidityWithErrors` matching the running bundle's Apple Developer ID Designated Requirement (`CFBundleIdentifier` + Team ID).
- **Logs:** `~/Library/Logs/Frazia.log` (rotates at `5 MB` to `Frazia.1.log`; override via `VH_LOG_FILE`).

---

## Contributing & References

- **Workflow:** Issues → Issue branch (`fix/` / `feat/` / `chore/`) → Pull Request → Verification → Merge to `main`. See [AGENTS.md](../AGENTS.md).
- **Analytics contract:** [docs/analytics-contract.md](analytics-contract.md)
- **Release process:** [docs/direct-release.md](direct-release.md)
- **Website maintenance:** [docs/github-pages.md](github-pages.md)
- **Validation reports:** [docs/validation/](validation/)
