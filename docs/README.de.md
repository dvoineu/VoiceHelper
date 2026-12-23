<div align="center">

<img src="../site/assets/icon-192.png" alt="Frazia App-Icon" width="96" height="96">

# Frazia

### Kostenlose Offline-Spracheingabe für den Mac — Text erscheint direkt am Cursor.

Drücke `⌥ Option + Space` in jeder App, sprich natürlich, und sauberer Text wird dort eingefügt, wo du gerade schreibst — ohne Fenster zu wechseln und ohne Cloud.

<p>
  <a href="../README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <strong>Deutsch</strong> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Download&color=2563EB" alt="Neuestes Release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% Offline · nur RAM">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-MIT-64748B" alt="MIT-Lizenz"></a>
</p>

<p>
  <a href="#installation"><strong>Installieren</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>Website</strong></a> ·
  <a href="#video-guide"><strong>Video (3 Min.)</strong></a> ·
  <a href="../CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="DEVELOPMENT.md"><strong>Für Entwickler</strong></a>
</p>

<br>

<img src="screenshots/demo-dictation.gif" alt="Frazia Live-Diktat-Demo — Option+Space drücken, sprechen, Text direkt am Cursor einfügen" width="840">

</div>

---

## Installation

Benötigt **macOS 15 Sequoia oder neuer** auf **Apple Silicon (M1–M5)**. Von Apple signiert und notarisiert.

**Option 1 — Homebrew (empfohlen):**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**Option 2 — Direkter Download:**

Lade die neueste **[Frazia DMG oder ZIP](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest)** herunter, ziehe **Frazia.app** in **Programme (Applications)** und starte sie.

> **Updates:** Nutze **Check for Updates…** über das Menüleisten-Symbol (oder `brew upgrade --cask frazia`) — Berechtigungen, Modelle und Einstellungen bleiben erhalten.
> *(Auf macOS 13–14 steht das notarisierte Legacy-Release [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11) bereit.)*

---

## Warum Frazia?

Tippen liegt bei ~45 Wörtern pro Minute, Sprechen bei ~160. **Frazia** läuft unauffällig in der macOS-Menüleiste und diktiert direkt in **Nachrichten, Mail, Slack, Telegram, Chrome, Notizen, Xcode, VS Code und Terminal**.

- **Komplett kostenlos & Open Source** — kein Abo, kein Konto und kein API-Schlüssel nötig.
- **Standardmäßig 100 % offline** — läuft lokal auf Apple Silicon mit automatischer Zeichensetzung und Textbereinigung.
- **Keine Audio-Speicherung standardmäßig** — Sprache bleibt nur während der Erkennung im RAM und wird sofort verworfen.
- **Kein Fokusverlust** — eine kompakte Wellenform erscheint neben dem Cursor, während dein aktives Fenster im Vordergrund bleibt.
- **Sicheres Einfügen** — bei Fensterwechsel oder Passwortfeldern hält Frazia den Text sicher im Verlauf bereit und stellt deine Zwischenablage automatisch wieder her.
- **Alltagstauglich** — zuverlässig mit AirPods und externen Mikrofonen, **14 Sprachen + Auto-Erkennung** sowie **Eigene Wörter** für Namen und Fachbegriffe.

---

## Video-Guide

Schau dir die **3-minütige 1080p-Einführung** (Englisch mit Kapiteln & Untertiteln) zu Installation, Berechtigungen, Modi, Kürzeln, Sprachbefehlen und Verlauf an:

<div align="center">

[![Frazia 3-Minuten-Video-Guide ansehen](screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

[English MP4 (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [Русская версия (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4) · [Interaktive Demo](https://dvoineu.github.io/Frazia/)

</div>

---

## So funktioniert's

1. **Kurzes 3-Schritte-Setup abschließen** (**Zugriff → Erkennung → Probediktat**) — Frazia führt dich direkt durch Mikrofon- und Bedienungshilfen-Berechtigung.
2. **Überall `⌥ Space` drücken** — einmal tippen zum Starten/Stoppen oder wie ein Walkie-Talkie gedrückt halten und zum Einfügen loslassen.
3. **Freihändig formatieren oder senden** — halte `⇧ Shift` beim Stoppen für sofortiges **Return**, oder nutze Sprachbefehle (`"new line"`, `"new paragraph"`, `"send it"`).

| Tastenkürzel | Aktion |
| --- | --- |
| `⌥ Space` tippen | Aufnahme starten; erneut tippen zum Stoppen & Einfügen |
| `⌥ Space` halten | Aufnahme während des Haltens; loslassen zum Einfügen |
| `⇧ Shift` + Stopp | Text einfügen und sofort **Return** zum Senden drücken |
| `⌥ ⇧ V` | Letztes Diktat an der aktuellen Cursorposition einfügen |
| `Esc` | Aufnahme oder Erkennung ohne Einfügen abbrechen |

<div align="center">
  <img src="screenshots/demo-voice-commands.gif" alt="Sprachbefehle-Demo: new line und new paragraph formatieren Notizen live" width="760">
</div>

---

## Oberfläche

<table>
  <tr>
    <td width="50%">
      <img src="screenshots/shortcuts-settings.png" alt="Frazia Tastenkürzel-Einstellungen">
      <p align="center"><strong>Tastenkürzel</strong> — Tippen oder Halten, Umschalten oder separate Push-to-Talk-Taste mit Konfliktprüfung.</p>
    </td>
    <td width="50%">
      <img src="screenshots/history-window.png" alt="Durchsuchbarer Verlauf mit Einfügen und Kopieren">
      <p align="center"><strong>Verlauf</strong> — frühere Diktate durchsuchen, Fehler filtern, erneut einfügen, kopieren oder neu erkennen.</p>
    </td>
  </tr>
</table>

---

## Offline-Modi & optionale Cloud

Frazia erkennt deinen Mac automatisch und markiert **Recommended for your Mac** unter **Settings → Recognition**:

| Modus | Ideal für | Speicher |
| --- | --- | --- |
| **Ultra-fast** | Blitzschnelle Antworten und kurze Notizen | 8 GB+ |
| **Standard** | Tägliches Diktieren mit viel freiem RAM | 8 GB+ |
| **High accuracy** | E-Mails, Dokumente, Zeichensetzung & Füllwort-Bereinigung | 8 GB+ |
| **Maximum accuracy** | Fachbegriffe, Zahlen & zweisprachige Texte (Zwei-Modell-Abgleich) | 16 GB+ |

Lokal angetrieben von **Whisper**, **MLX**-Textbereinigung und **Gemma 4 Audio**. Optional lassen sich **Deepgram** (Echtzeit-Streaming) oder **OpenAI / Groq** mit eigenem API-Schlüssel im macOS-Schlüsselbund verbinden.

---

## Datenschutz

- **Audio bleibt auf deinem Mac:** Offline-Modi senden nichts ins Internet; standardmäßig bleiben Aufnahmen nur im RAM und werden direkt danach gelöscht.
- **Optionaler verschlüsselter Verlauf:** 24-Stunden- oder 7-Tage-Verlauf wird lokal über einen Schlüssel im macOS-Schlüsselbund verschlüsselt.
- **Transparente Nutzungsstatistik:** Offizielle Builds senden nur minimale, nicht-personenbezogene Zähler (Besuche, Downloads, Start, Diktat-Status) mit anonymisierten IPs an PostHog EU — **niemals Audio, Text, Zwischenablage, App-Namen oder Schlüssel.** Details: [analytics-contract.md](analytics-contract.md).

---

<details>
<summary><strong>FAQ &amp; Hilfe</strong></summary>

- **Warum braucht Frazia Bedienungshilfen (Accessibility)?** macOS verlangt dies für jede App, die den Textcursor findet und Text in andere Fenster einfügt. Ohne Berechtigung kannst du weiterhin diktieren und aus dem Verlauf kopieren.
- **Nach einem Update wird kein Text eingefügt:** Klicke unter **Settings → General → Access** auf **Reset & Request Again…**, um den Eintrag zu erneuern.
- **`⌥ Space` reagiert nicht:** Eventuell belegt eine andere App (z. B. Superwhisper) das Kürzel — ändere es unter **Settings → Shortcuts**.

</details>

---

## Für Entwickler

Quellcode bauen, Architektur ansehen, Tests ausführen oder mitwirken:

- **[Development Guide (EN)](DEVELOPMENT.md)** — `./build.sh`, Projektstruktur, Tests, Diagnose-Flags & technische Limits
- **[Mitwirken](../CONTRIBUTING.md)** · **[Sicherheit](../SECURITY.md)** · **[Discussions](https://github.com/dvoineu/VoiceHelper/discussions)** · **[Changelog](../CHANGELOG.md)** · **[MIT-Lizenz](../LICENSE)**
