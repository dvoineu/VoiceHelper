<div align="center">

<img src="site/assets/icon-192.png" alt="Frazia app icon" width="96" height="96">

# Frazia

### Free, offline voice typing for Mac — text appears right at your cursor.

Press `⌥ Option + Space` in any app, speak naturally, and clean text is inserted where you are typing — without switching windows or leaving your Mac.

<p>
  <strong>English</strong> ·
  <a href="docs/README.ru.md">Русский</a> ·
  <a href="docs/README.de.md">Deutsch</a> ·
  <a href="docs/README.es.md">Español</a> ·
  <a href="docs/README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Download&color=2563EB" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% Offline, RAM Only">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-64748B" alt="MIT License"></a>
</p>

<p>
  <a href="#install"><strong>Install</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>Website</strong></a> ·
  <a href="#video-guide"><strong>3-Min Video</strong></a> ·
  <a href="CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="docs/DEVELOPMENT.md"><strong>For Developers</strong></a>
</p>

<br>

<img src="docs/screenshots/demo-dictation.gif" alt="Frazia live dictation demo — press Option+Space, speak with the floating waveform HUD, insert and send text at the cursor" width="840">

</div>

---

## Install

Requires **macOS 15 Sequoia or later** on **Apple Silicon (M1–M5)**. Signed and notarized by Apple.

**Option 1 — Homebrew (recommended):**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**Option 2 — Direct download:**

Download the latest **[Frazia DMG or ZIP](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest)**, drag **Frazia.app** into **Applications**, and launch it.

> **Updates:** Use **Check for Updates…** in the menu bar icon (or `brew upgrade --cask frazia`) — your permissions, shortcuts, models, and settings stay intact.
> *(Using macOS 13–14? Install the notarized legacy release [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11).)*

---

## Why Frazia?

Most people type ~45 words per minute and speak ~160. **Frazia** sits quietly in your macOS menu bar and lets you speak into **Messages, Mail, Slack, Telegram, Chrome, Notes, Xcode, VS Code, Terminal** — anywhere you can type.

- **Completely free & open source** — no subscription, no account, and no API key required.
- **100% offline by default** — runs on your Mac's Apple Silicon GPU with automatic on-device punctuation and cleanup.
- **Zero audio storage by default** — speech lives in memory only while recognizing and is erased right after.
- **Never steals focus** — a compact floating waveform appears beside your cursor while your active window stays in front.
- **Safe insertion** — if you switch windows mid-sentence or click a password field, Frazia holds your text safely in History instead of typing in the wrong place, and restores your clipboard automatically.
- **Made for real Mac setups** — works reliably with AirPods and external microphones, supports **14 languages + Auto-detect**, and lets you add **Custom words** for names and technical terms.

---

## Video Guide

Watch the **3-minute narrated 1080p walkthrough** (with chapters and subtitles) covering installation, macOS permissions, choosing a mode, shortcuts, voice commands, and History:

<div align="center">

[![Watch Frazia 3-minute walkthrough in English](docs/screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

[English MP4 (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [Русская видеоинструкция (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4) · [Interactive web demo](https://dvoineu.github.io/Frazia/)

</div>

---

## How to Use It

1. **Finish the quick 3-step setup** on first launch (**Access → Recognition → Try dictation**) — Frazia guides you straight into System Settings to enable Microphone and Accessibility.
2. **Press `⌥ Space` anywhere** — tap once to start and tap again to stop, or hold like a walkie-talkie and release to insert.
3. **Format or send hands-free** — hold `⇧ Shift` when stopping to insert and press **Return**, or speak a formatting command.

### Keyboard Shortcuts

| Shortcut | What it does |
| --- | --- |
| Tap `⌥ Space` | Start recording; tap again to stop and insert |
| Hold `⌥ Space` | Record while held; release to insert immediately |
| `⇧ Shift` + stop | Insert text and press **Return** to send right away |
| `⌥ ⇧ V` | Paste your last dictation wherever the cursor is |
| `Esc` | Cancel recording or recognition without inserting |

### Spoken Commands

| Say (EN) | Say (RU) | Result |
| --- | --- | --- |
| `"new line"` | `«новая строка»` | Line break (`↵`) |
| `"new paragraph"` | `«новый абзац»` | Blank line between paragraphs (`¶`) |
| `"send it"` *(at the end)* | `«отправь»` / `«отправить»` | Insert text and press **Return** |

*Commands only trigger when spoken as a standalone phrase after a pause — saying "add a new line to the table" stays normal text.*

<div align="center">
  <img src="docs/screenshots/demo-voice-commands.gif" alt="Voice commands demo — saying new line and new paragraph formats notes live" width="760">
</div>

---

## Interface

<table>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/shortcuts-settings.png" alt="Frazia Shortcuts settings window">
      <p align="center"><strong>Shortcuts</strong> — choose Tap or hold, Tap to toggle, or separate Push-to-talk keys with live conflict detection.</p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/history-window.png" alt="Searchable History window with Paste and Copy">
      <p align="center"><strong>History</strong> — search past dictations, filter missed insertions or errors, and paste, copy, or re-recognize anytime.</p>
    </td>
  </tr>
</table>

---

## Offline Modes & Optional Cloud

Frazia inspects your Mac's chip and memory and automatically highlights **Recommended for your Mac** in **Settings → Recognition** (you can also switch modes from the menu bar):

| Mode | Best for | Memory |
| --- | --- | --- |
| **Ultra-fast** | Instant replies and short notes | 8 GB+ |
| **Standard** | Everyday dictation with plenty of free RAM | 8 GB+ |
| **High accuracy** | Emails, docs, punctuation & filler-word cleanup | 8 GB+ |
| **Maximum accuracy** | Technical terms, numbers & bilingual speech (two-model cross-check) | 16 GB+ |

Powered locally on Apple Silicon by **Whisper**, **MLX** on-device cleanup, and **Gemma 4 Audio**, with one-click downloads and **Remove Unused** to reclaim disk space anytime.

Prefer cloud recognition? Optionally connect **Deepgram** (real-time streaming) or **OpenAI / Groq** (any compatible `/audio/transcriptions` endpoint) using your own API key stored in macOS Keychain.

---

## Privacy

- **Audio stays on your Mac:** offline modes never send speech over the internet, and by default recordings live in RAM only and are deleted immediately after recognition.
- **Optional encrypted History:** if you turn on 24-hour or 7-day History, saved items are encrypted locally using a key in your macOS Keychain.
- **Transparent usage statistics:** official signed builds send minimal non-personal event counters (visits, downloads, launch, dictation outcome categories) to PostHog EU with anonymized IPs. **Voice recordings, recognized text, clipboard contents, app names, and credentials are never collected.** Full details: [docs/analytics-contract.md](docs/analytics-contract.md).

---

<details>
<summary><strong>FAQ &amp; Troubleshooting</strong></summary>

- **Why does Frazia ask for Accessibility permission?** macOS requires Accessibility for any app that locates the active text caret and inserts text into another window. Without it, you can still dictate and copy results from History.
- **Text didn't appear after updating or switching builds:** open **Settings → General → Access** and click **Reset & Request Again…** to refresh the macOS Accessibility entry.
- **`⌥ Space` doesn't trigger:** another utility (such as Superwhisper or a launcher) may already use `⌥ Space`. Reassign the shortcut in **Settings → Shortcuts**.
- **Upgrading from the older VoiceHelper app?** Quit `VoiceHelper`, move `VoiceHelper.app` to Trash, and install `Frazia.app` in **Applications** — your models, settings, and keys carry over automatically.

</details>

---

## For Developers

Want to build from source, inspect the Swift/MLX/Whisper architecture, run the test suite, or contribute?

- **[Development Guide](docs/DEVELOPMENT.md)** — building `./build.sh`, project layout, tests, diagnostic flags & technical limits
- **[Contributing Guide](CONTRIBUTING.md)** · **[Security Policy](SECURITY.md)** · **[Discussions](https://github.com/dvoineu/VoiceHelper/discussions)**
- **[Changelog](CHANGELOG.md)** · **[Issues](https://github.com/dvoineu/VoiceHelper/issues)** · **[Releases](https://github.com/dvoineu/VoiceHelper/releases)** · **[MIT License](LICENSE)**
