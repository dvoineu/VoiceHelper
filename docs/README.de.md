<div align="center">

<img src="../site/assets/icon-192.png" alt="Frazia App-Icon" width="96" height="96">

# Frazia

### Kostenlose Offline-Spracheingabe für macOS — Text erscheint direkt am Cursor.

Drücke `⌥ Option + Space` in jeder Mac-App, sprich natürlich — und sauberer Text wird direkt an der Schreibmarke eingefügt, ohne den Fensterfokus zu stehlen.

<p>
  <a href="../README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <strong>Deutsch</strong> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Release&color=2563EB" alt="Neuestes Release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% Offline, nur im RAM">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><strong>DMG herunterladen</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>Offizielle Website</strong></a> ·
  <a href="#video-anleitung"><strong>Video-Guide (3 Min.)</strong></a> ·
  <a href="../CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="https://github.com/dvoineu/VoiceHelper/issues"><strong>Issues</strong></a>
</p>

<br>

<img src="screenshots/demo-dictation.gif" alt="Frazia Live-Diktat-Demo — Option+Space drücken, sprechen, Text direkt am Cursor einfügen" width="840">

</div>

---

## Warum Frazia?

Durchschnittliches Tippen liegt bei ~45 Wörtern pro Minute, Sprechen bei ~160. **Frazia** ist eine native Swift/SwiftUI-Menüleisten-App für macOS, mit der du direkt in **Nachrichten, Mail, Slack, Telegram, Chrome, Notizen, Xcode, VS Code und Terminal** diktieren kannst.

- **Kostenlos & Open Source** — kein Abo, kein Konto und kein API-Schlüssel für die lokale Erkennung erforderlich.
- **Standardmäßig 100 % offline** — führt Whisper (`whisper.cpp`), Qwen3-ASR & Qwen 3.5 (`MLX Swift`) sowie Gemma 4 Audio (`llama.cpp`) direkt auf Apple Silicon GPU und Neural Engine aus.
- **Keine Audio-Speicherung standardmäßig** — Sprache bleibt nur während der Erkennung im RAM und wird sofort danach verworfen.
- **Kein Fokusverlust** — ein kompaktes schwebendes HUD erscheint direkt neben dem Cursor, während dein aktives Fenster im Vordergrund bleibt.
- **Sicheres Einfügen** — wechselst du mitten im Satz das Fenster oder ein Passwortfeld erhält den Fokus, pausiert Frazia das Einfügen und hält den Text im Verlauf bereit.
- **Signiert & notarisiert** — mit Apple Developer ID signiert, notarisiert und mit integrierten Sparkle-2-Updates (Ed25519 + Apple Designated Requirement).

---

## Video-Anleitung

Klicke auf das Vorschaubild für den **3-minütigen Video-Guide (1080p, Englisch mit Untertiteln)** zu Installation, macOS-Berechtigungen, Modellauswahl, `⌥ Space`-Modi, Sprachbefehlen und Verlauf:

<div align="center">

[![Frazia 3-Minuten-Video-Guide ansehen](screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

**Direktes MP4 (1080p):** [English Walkthrough (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [Русская версия (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4)

</div>

---

## Screenshots & Funktionen

<table>
  <tr>
    <td width="50%">
      <img src="screenshots/dictation-hud.png" alt="Schwebendes Diktat-HUD am Cursor">
      <p align="center"><strong>HUD direkt am Cursor</strong> — Wellenform, Timer und Status ohne Fokusverlust.</p>
    </td>
    <td width="50%">
      <img src="screenshots/voice-commands.png" alt="Sprachbefehle zur Textformatierung">
      <p align="center"><strong>Sprachbefehle</strong> — <code>"new line"</code>, <code>"new paragraph"</code> und <code>"send it"</code> (EN &amp; RU).</p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="screenshots/shortcuts-settings.png" alt="Tastenkürzel-Einstellungen">
      <p align="center"><strong>Flexible Tastenkürzel</strong> — Tippen oder Halten, Umschalten oder separate Push-to-Talk-Taste.</p>
    </td>
    <td width="50%">
      <img src="screenshots/history-window.png" alt="Durchsuchbarer Verlauf mit Einfügen und Kopieren">
      <p align="center"><strong>Verlauf &amp; Wiederherstellung</strong> — durchsuchen, filtern, erneut kopieren oder neu erkennen.</p>
    </td>
  </tr>
</table>

---

## Tastenkürzel

<div align="center">
  <img src="screenshots/cheat-sheet.png" alt="Frazia Tastenkürzel-Übersicht" width="760">
</div>

| Tastenkürzel | Aktion |
| --- | --- |
| `⌥ Space` tippen | Aufnahme starten; erneut tippen zum Stoppen & Einfügen |
| `⌥ Space` halten | Aufnahme während des Haltens (> 0,3 s); loslassen zum Einfügen |
| `⇧ Shift` + Stopp | Text einfügen und sofort **Return** zum Senden drücken |
| `⌥ ⇧ V` | Letztes Diktat an der aktuellen Cursorposition einfügen |
| `Esc` | Aufnahme, Erkennung oder laufende Eingabe abbrechen |

---

## Vier Offline-Modi & Cloud-Engines

Frazia erkennt Chip und Arbeitsspeicher deines Macs automatisch und empfiehlt den passenden Modus unter **Settings → Recognition**:

| Modus | Ideal für | Min. RAM | Lokale Pipeline |
| --- | --- | --- | --- |
| **Ultra-fast** | Blitzschnelle Antworten & kurze Notizen | 8 GB | Whisper (`Small` / `Large v3 Turbo`) über `whisper.cpp` Metal |
| **Standard** | Tägliches Diktieren mit viel freiem RAM | 8 GB | Whisper `Large v3 Turbo` (+ `Qwen 3.5 4B` MLX ab 16 GB) |
| **High accuracy** | E-Mails, Dokumente & Fachbegriffe | 8 GB | Whisper `Large v3 Turbo` + lokale MLX-Textbereinigung (`Qwen 3.5` / `Gemma 4`) |
| **Maximum accuracy** | Komplexe Begriffe, Zahlen & mehrsprachige Texte | 16 GB+ | Zwei-Modell-Abgleich: Whisper `Large v3 Turbo` + `Gemma 4 E2B Audio` (`llama.cpp`) → `Gemma 4 E4B` MLX |

Optional unterstützt Frazia **Deepgram** (Echtzeit-WebSocket-Streaming) sowie **OpenAI / Groq / beliebige `/audio/transcriptions`-APIs** mit eigenem API-Key im macOS-Schlüsselbund. Außerdem an Bord: **14 Sprachen + Auto-Erkennung**, **Eigene Wörter**, **Silero VAD 6.2.0** für mehrminütige Diktate und **CoreAudio `AUHAL`** (keine Bluetooth-Aggregate-Device-Probleme mit AirPods).

---

## Installation

**Voraussetzungen:** macOS 15 Sequoia oder neuer auf Apple Silicon (M1–M5). *(Für macOS 13–14 steht [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11) bereit.)*

**Via Homebrew:**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**Oder DMG/ZIP herunterladen:** [Neuestes Release](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest) → **Frazia.app** in **`/Applications`** ziehen.

---

## Aus dem Quellcode bauen

Voraussetzungen: macOS 15+, Xcode (Swift 6.2) und `cmake` (`brew install cmake`).

```bash
git clone https://github.com/dvoineu/VoiceHelper.git
cd VoiceHelper
./build.sh
open 'build/Frazia Dev.app'
```

Weitere technische Details, Architektur und Fehlerbehebung findest du in der [englischen Hauptdokumentation](../README.md) und im [Changelog](../CHANGELOG.md).
