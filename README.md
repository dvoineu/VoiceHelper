<div align="center">

<img src="site/assets/icon-192.png" alt="Frazia app icon" width="96" height="96">

# Frazia

### Free, offline-first voice typing for macOS — text appears right at your cursor.

Press `⌥ Option + Space` in any Mac app, speak naturally, and clean text is inserted at the caret without stealing focus.

<p>
  <strong>English</strong> ·
  <a href="docs/README.ru.md">Русский</a> ·
  <a href="docs/README.de.md">Deutsch</a> ·
  <a href="docs/README.es.md">Español</a> ·
  <a href="docs/README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Release&color=2563EB" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% Offline, RAM Only">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><strong>Download DMG</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>Official Website</strong></a> ·
  <a href="#video-walkthrough"><strong>Video Guide (3 min)</strong></a> ·
  <a href="CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="https://github.com/dvoineu/VoiceHelper/issues"><strong>Issues</strong></a>
</p>

<br>

<img src="docs/screenshots/demo-dictation.gif" alt="Frazia live dictation demo — press Option+Space, speak with the floating waveform HUD, insert and send text at the cursor" width="840">

</div>

---

## Why Frazia?

Typing is ~45 words per minute. Speaking is ~160. **Frazia** is a native Swift/SwiftUI macOS menu-bar utility that lets you dictate straight into **Messages, Mail, Slack, Telegram, Chrome, Notes, Xcode, VS Code, Terminal** — anywhere you can place a text cursor.

- **Free & open source** — no subscription, no account, and no API key needed for local recognition.
- **100% offline by default** — runs Whisper (`whisper.cpp`), Qwen3-ASR & Qwen 3.5 (`MLX Swift`), and Gemma 4 Audio (`llama.cpp`) directly on your Apple Silicon GPU and Neural Engine.
- **Zero audio retention by default** — speech lives in RAM only during recognition and is discarded immediately afterward.
- **Never steals focus** — a compact floating HUD appears right beside your cursor while your active window stays in front.
- **Safe insertion** — if you switch windows mid-sentence or focus a password input, Frazia holds insertion so text never lands in the wrong place.
- **Signed & notarized** — Developer ID signed, Apple notarized, with built-in Sparkle 2 updates verified by both Ed25519 and Apple Designated Requirement.

---

## Video Walkthrough

Click below to watch the **3-minute narrated 1080p walkthrough** (with chapters and subtitles) covering installation, macOS permissions, model choice, `⌥ Space` modes, voice commands, and History:

<div align="center">

[![Watch Frazia 3-minute walkthrough in English](docs/screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

**Direct 1080p MP4:** [English walkthrough (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [Русская видеоинструкция (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4) · [Interactive web simulator](https://dvoineu.github.io/Frazia/)

</div>

---

## How It Works

1. **Install Frazia** via Homebrew or the notarized DMG and launch it from **Applications** — a minimal waveform icon appears in the menu bar.
2. **Complete the 3-step guided setup** (**Access → Recognition → Try dictation**):
   - Grant **Microphone** and **Accessibility** access. Clicking **Allow…** animates a guided card straight into **System Settings** with a draggable **Frazia** pill you can drop onto the Accessibility list.
   - Choose your offline recognition mode (automatically matched to your Mac's chip and memory) or connect an optional cloud API.
   - Test `⌥ Space` inside the built-in trial field.
3. **Dictate anywhere**:
   - **Tap `⌥ Space`** to start, speak, and tap again to stop and insert — or **hold `⌥ Space`** like a walkie-talkie and release to insert.
   - Hold **`⇧ Shift`** as you stop to insert and press **Return** automatically.

---

## Screenshots & Features

<table>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/dictation-hud.png" alt="Floating dictation HUD right beside the active cursor">
      <p align="center"><strong>Cursor-level floating HUD</strong> — shows live audio waveform, timer, and status without stealing window focus.</p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/voice-commands.png" alt="Spoken formatting commands in English and Russian">
      <p align="center"><strong>Spoken formatting commands</strong> — say <code>"new line"</code>, <code>"new paragraph"</code>, or <code>"send it"</code> hands-free in EN &amp; RU.</p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/shortcuts-settings.png" alt="Frazia Shortcuts settings window">
      <p align="center"><strong>Flexible shortcuts</strong> — Tap or hold, Tap to toggle, or separate Push-to-talk keys with live conflict checks.</p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/history-window.png" alt="Searchable History window with Paste and Copy actions">
      <p align="center"><strong>Searchable History &amp; recovery</strong> — filter by <code>All</code>, <code>Not inserted</code>, or <code>Errors</code>; paste, copy, or re-recognize anytime.</p>
    </td>
  </tr>
</table>

<div align="center">

<img src="docs/screenshots/demo-voice-commands.gif" alt="Voice commands demo — saying new line and new paragraph formats notes live" width="760">

*Hands-free formatting with spoken commands (`"new line"`, `"new paragraph"`, `"send it"`).*

</div>

---

## Shortcuts & Voice Commands

<div align="center">
  <img src="docs/screenshots/cheat-sheet.png" alt="Frazia keyboard shortcuts cheat sheet" width="760">
</div>

| Shortcut | Action |
| --- | --- |
| Tap `⌥ Space` | Start recording; tap again to stop and insert at the cursor |
| Hold `⌥ Space` | Record while held (> 0.3 s); release to insert immediately (**Tap or hold** mode) |
| `⇧ Shift` + stop | Insert text and press **Return** to send right away |
| `⌥ ⇧ V` | **Paste Last Dictation** wherever the cursor is now |
| `Esc` | Cancel active recording, recognition, or remaining typing |

| Spoken command (EN) | Spoken command (RU) | Effect |
| --- | --- | --- |
| `"new line"` | `«новая строка»` | Inserts a line break (`↵`) |
| `"new paragraph"` | `«новый абзац»` | Inserts a blank line between paragraphs (`¶`) |
| `"send it"` *(at the end)* | `«отправь»` / `«отправить»` | Inserts text and presses **Return** |

> Spoken commands trigger only when spoken as a standalone phrase between pauses/punctuation — saying *"add a new line to the table"* stays ordinary text.

---

## Recognition Modes & Engines

Frazia automatically inspects your Mac's chip and unified memory and recommends the ideal offline mode in **Settings → Recognition** (and directly from the menu bar):

### Hardware-Aware Offline Modes (100% On-Device)

| Mode | Best for | Min RAM | On-device pipeline |
| --- | --- | --- | --- |
| **Ultra-fast** | Instant replies & short notes | 8 GB | Whisper (`Small` / `Large v3 Turbo`) via `whisper.cpp` Metal |
| **Standard** | Everyday dictation with plenty of free RAM | 8 GB | Whisper `Large v3 Turbo` (+ `Qwen 3.5 4B` MLX polish on 16 GB+ Macs) |
| **High accuracy** | Emails, docs, mixed RU/EN & technical terms | 8 GB | Whisper `Large v3 Turbo` + on-device MLX text cleanup (`Qwen 3.5` / `Gemma 4`) |
| **Maximum accuracy** | Complex speech, names, numbers & bilingual text | 16 GB+ | Two-model cross-check: Whisper `Large v3 Turbo` + `Gemma 4 E2B Audio` (`llama.cpp`) → `Gemma 4 E4B` MLX |

- **On-device text cleanup styles:** **Off**, **Fix errors and punctuation**, or **Remove fillers and polish** (removes hesitation words and spoken self-corrections).
- **Custom words & 14 languages + Auto-detect:** sharpen names, product terms, and acronyms in **Settings → Recognition → Custom words**.
- **Pause-aligned long dictation:** built-in **Silero VAD 6.2.0** splits multi-minute recordings cleanly on natural pauses strictly in memory (up to 10 minutes per dictation) and gives quiet speech a fair recognition pass.
- **Verified downloads & one-click cleanup:** every model pulls from pinned Hugging Face commits with size & SHA-256 verification, automatic 5-minute idle unloading, and **Remove Unused** to reclaim disk space without touching your active mode.

### Optional Cloud Engines (Bring Your Own Key)

| Engine | Mode | Notes |
| --- | --- | --- |
| **Deepgram** | Real-time WebSocket streaming | Text streams while you speak; API key stored in macOS Keychain |
| **OpenAI / Groq / Custom** | Any `/audio/transcriptions` endpoint | Transcribes when you stop; one-click key verification |

---

## Installation

### Requirements

- **macOS 15 Sequoia or later** on **Apple Silicon (M1–M5)**
  *(Users on macOS 13–14 can install the legacy notarized build [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11).)*

### Option 1: Homebrew Cask (Recommended)

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

To update or uninstall later:

```bash
brew upgrade --cask frazia
brew uninstall --cask frazia
```

### Option 2: Direct Download (DMG / ZIP)

1. Download the latest signed and Apple-notarized **DMG** or **ZIP** from [**Releases**](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest) (SHA-256 checksums included).
2. Drag **Frazia.app** into **`/Applications`** and launch it from Applications (not from the mounted DMG).

### Built-In Updates

Choose **Check for Updates…** from the Frazia menu bar icon or configure **Settings → General → Updates** (`Stable` or `Beta` channels). Updates use Sparkle 2 with strict **Ed25519 + Apple Developer ID Designated Requirement** verification and keep your Accessibility permission, shortcuts, downloaded models, History, and Keychain API keys intact.

> **Upgrading from the old VoiceHelper app?** Quit `VoiceHelper`, move `VoiceHelper.app` to Trash, and install `Frazia.app` in `/Applications`. Your existing settings, models, and Keychain keys are preserved.

---

## Privacy, Safety & Reliability

- **Audio stays in RAM by default:** **Save dictations** defaults to **Off — memory only**. Audio is erased as soon as recognition completes. Optional **24-hour** or **7-day** History encrypts files on disk with **AES-GCM** using a key stored only in your macOS Keychain (`0700`/`0600`, excluded from backups).
- **Focus & password guard:** Frazia tracks the originating app, Accessibility element, window, and caret. If focus changes or enters a secure/password field, insertion stops safely and holds the text in History for **Copy** or `⌥ ⇧ V`.
- **Smart clipboard restoration:** preserves all pasteboard formats and restores your previous clipboard automatically after verified paste without overwriting anything you copied manually.
- **Bluetooth-safe CoreAudio `AUHAL` capture:** direct input-only audio capture avoids macOS Aggregate Device creation, `coreaudiod` CPU spikes, and freezes when using AirPods or virtual audio drivers (Teams, Zoom, BlackHole). **Auto** microphone selection automatically prefers physical mics over virtual drivers.
- **Stop after a pause:** optional automatic stop (`Off` / `1.5` / `2` / `3 s`) when dictating in tap mode.
- **Transparent usage analytics:** official notarized builds send minimal, explicit product-health events (`site_visited`, `download_clicked`, `app_first_observed`, `setup_outcome`, `dictation_finished`, and bounded error categories) to PostHog EU Cloud with IP anonymization enabled. **Speech, recognized text, clipboard contents, target app names, URLs, and credentials are never collected.** Development builds (`./build.sh`) never send analytics. See [docs/analytics-contract.md](docs/analytics-contract.md) for the exact specification.

---

## Build from Source & Architecture

### Prerequisites

- macOS 15+ (Apple Silicon)
- Xcode with Swift 6.2 toolchain
- CMake (`brew install cmake`)

### Build & Run Isolated Dev App

```bash
git clone https://github.com/dvoineu/VoiceHelper.git
cd VoiceHelper
./build.sh
open 'build/Frazia Dev.app'
```

`./build.sh` builds pinned revisions of `Vendor/whisper.cpp` and `Vendor/llama.cpp` with embedded Metal shaders, compiles the Swift/MLX target, and packages an isolated **`build/Frazia Dev.app`** (`dev.voicehelper.VoiceHelper.dev`) with its own Keychain namespace and storage directory — it **never** overwrites `/Applications/Frazia.app`, never resets production Accessibility permissions, and disables PostHog analytics.

### Run Tests & Diagnostics

```bash
swift test                                     # Swift unit & integration tests
python3 Tests/packaging_test.py                # Bundle staging & signing checks
python3 Tests/site_test.py                     # Website & Sparkle appcast verification
node Tests/site_analytics_test.mjs             # Website analytics contract tests
```

Useful launch flags on `build/Frazia Dev.app/Contents/MacOS/Frazia`:
- `--onboarding` — reopen the guided setup wizard
- `--settings` — open Settings directly
- `--record-test` — 350 ms RAM-only microphone hardware smoke test
- `--transcribe-test Vendor/whisper.cpp/samples/jfk.wav local --model tiny` — offline transcription check

### Project Layout

```text
Sources/Frazia/
├── FraziaApp.swift                    Menu bar status item, windows & launch coordinator
├── AppState.swift                     Dictation lifecycle: hotkey → capture → ASR → insert
├── HotkeyManager.swift                Global hotkeys (Carbon RegisterEventHotKey)
├── AudioCaptureEngine.swift           Direct input-only CoreAudio AUHAL capture
├── AudioDeviceManager.swift           Smart Auto mic selection & interruption handling
├── SpeechDetector.swift               Built-in Silero VAD 6.2.0 (CPU, offline)
├── LocalTranscriptionPipeline.swift   4 hardware-aware modes, VAD chunking & memory eviction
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
├── SettingsView.swift                 Native macOS sidebar Settings & History UI
├── ModelCatalog.swift / ModelStore    Pinned Hugging Face downloads with SHA-256 verification
├── SessionStore.swift                 RAM-only default + optional AES-GCM encrypted History
└── UpdateController.swift             Sparkle 2 updater with Ed25519 + Developer ID checks
site/                                  Official bilingual website & video guides (GitHub Pages)
docs/                                  Release notes, analytics contract & validation reports
```

---

<details>
<summary><strong>Troubleshooting</strong></summary>

- **Accessibility stops working after replacing an unsigned dev build:** macOS ties Accessibility permissions to the app's code signature. Official Developer ID updates preserve permissions automatically; if switching from a dev build, click **Reset & Request Again…** in **Settings → General → Access**.
- **`⌥ Space` doesn't trigger:** check for conflicts with another dictation/launcher app (such as Superwhisper) and reassign the shortcut in **Settings → Shortcuts**.
- **Text wasn't inserted into a Chromium/Electron window:** Frazia automatically recovers focus when a window has a single editable text field; if multiple fields exist, click directly into the target field first or press `⌥ ⇧ V` to paste the saved result.
- **"Model not downloaded yet":** open **Settings → Recognition** and download the mode marked **Recommended for your Mac**.
- **Logs:** written to `~/Library/Logs/Frazia.log` (rotates at 5 MB, one backup `Frazia.1.log`).

</details>

<details>
<summary><strong>Technical Limits, Cancellation & Recovery Details</strong></summary>

- **Maximum recording length:** 10 minutes per dictation (9,600,000 mono Float32 samples). When reached, capture stops cleanly and keeps recorded audio in **History** for manual **Recognize Again…**.
- **Timeouts:** HTTP connect `15 s`, stalled progress `30 s`, total HTTP request `120 s`; Deepgram connect `15 s`, stall `30 s`, session `30 min`, post-stop finalization `5 s`; local model queue + inference `180 s`; clean native worker shutdown on quit `3 s`.
- **No silent paid retries:** on network failure, Frazia never retries paid cloud endpoints automatically — use **History → Recognize Again…** to retry explicitly.
- **Storage quotas (when History saving is enabled):** 256 MiB total, 64 MiB audio per dictation, 200 sessions. Existing recordings are never silently evicted.
- **Validation reports:** see [`docs/validation/`](docs/validation/) for test matrices covering cancellation, crash recovery, insertion safety, audio hardware, resource budgets, quiet speech, and Sparkle updates.

</details>

---

## Contributing & Links

- **Development workflow:** Issues → Issue branch → Pull Request → Verification → Merge into `main` (see [AGENTS.md](AGENTS.md)).
- **Website & interactive demo:** [dvoineu.github.io/Frazia](https://dvoineu.github.io/Frazia/)
- **Signed releases & checksums:** [dvoineu/VoiceHelper-downloads](https://github.com/dvoineu/VoiceHelper-downloads/releases)
- **Homebrew tap:** [dvoineu/homebrew-tap](https://github.com/dvoineu/homebrew-tap)
- **Release history:** [CHANGELOG.md](CHANGELOG.md)
