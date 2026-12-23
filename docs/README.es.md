<div align="center">

<img src="../site/assets/icon-192.png" alt="Icono de Frazia" width="96" height="96">

# Frazia

### Dictado por voz gratuito y 100 % offline para macOS — el texto aparece justo en tu cursor.

Pulsa `⌥ Option + Space` en cualquier app de Mac, habla con naturalidad y el texto limpio se inserta en el cursor sin robar el foco de la ventana.

<p>
  <a href="../README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <strong>Español</strong> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Release&color=2563EB" alt="Última versión"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% Offline, solo en RAM">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><strong>Descargar DMG</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>Sitio web oficial</strong></a> ·
  <a href="#guía-en-video"><strong>Video guía (3 min)</strong></a> ·
  <a href="../CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="https://github.com/dvoineu/VoiceHelper/issues"><strong>Issues</strong></a>
</p>

<br>

<img src="screenshots/demo-dictation.gif" alt="Demostración de dictado en vivo de Frazia: pulsa Option+Space, habla y el texto aparece en el cursor" width="840">

</div>

---

## ¿Por qué Frazia?

Escribir con teclado promedia ~45 palabras por minuto; hablar, ~160. **Frazia** es una utilidad nativa en Swift/SwiftUI para la barra de menús de macOS que te permite dictar directamente en **Mensajes, Mail, Slack, Telegram, Chrome, Notas, Xcode, VS Code y Terminal**.

- **Gratuita y de código abierto** — sin suscripciones, sin cuenta y sin clave API para el reconocimiento local.
- **100 % offline por defecto** — ejecuta Whisper (`whisper.cpp`), Qwen3-ASR y Qwen 3.5 (`MLX Swift`), y Gemma 4 Audio (`llama.cpp`) en la GPU y Neural Engine de Apple Silicon.
- **Cero retención de audio por defecto** — el audio vive únicamente en RAM durante el reconocimiento y se borra al instante.
- **Nunca roba el foco** — un panel flotante minimalista aparece junto al cursor mientras tu ventana activa permanece al frente.
- **Inserción segura** — si cambias de ventana a mitad de frase o entras en un campo de contraseña, Frazia detiene la inserción y guarda el texto en el Historial.
- **Firmada y notarizada por Apple** — firma Developer ID, notarización de Apple y actualizaciones integradas con Sparkle 2 (Ed25519 + Apple Designated Requirement).

---

## Guía en video

Haz clic abajo para ver la **guía narrada de 3 minutos en 1080p** (inglés con subtítulos y capítulos) sobre instalación, permisos de macOS, modelos, modos de `⌥ Space`, comandos de voz e Historial:

<div align="center">

[![Ver video guía de 3 minutos de Frazia](screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

**MP4 directo (1080p):** [Guía en inglés (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [Guía en ruso (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4)

</div>

---

## Capturas y funciones

<table>
  <tr>
    <td width="50%">
      <img src="screenshots/dictation-hud.png" alt="Panel flotante junto al cursor">
      <p align="center"><strong>HUD junto al cursor</strong> — onda de voz en vivo, temporizador y estado sin quitar el foco.</p>
    </td>
    <td width="50%">
      <img src="screenshots/voice-commands.png" alt="Comandos de voz para formato">
      <p align="center"><strong>Comandos de voz</strong> — <code>"new line"</code>, <code>"new paragraph"</code> y <code>"send it"</code> sin manos (EN y RU).</p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="screenshots/shortcuts-settings.png" alt="Configuración de atajos de teclado">
      <p align="center"><strong>Atajos flexibles</strong> — pulsar o mantener, alternar, o tecla dedicada de pulsar para hablar.</p>
    </td>
    <td width="50%">
      <img src="screenshots/history-window.png" alt="Ventana de Historial con búsqueda y copiar">
      <p align="center"><strong>Historial y recuperación</strong> — busca, filtra, vuelve a pegar, copia o re-reconoce dictados.</p>
    </td>
  </tr>
</table>

---

## Atajos de teclado

<div align="center">
  <img src="screenshots/cheat-sheet.png" alt="Resumen de atajos de Frazia" width="760">
</div>

| Atajo | Acción |
| --- | --- |
| Pulsar `⌥ Space` | Iniciar grabación; volver a pulsar para detener e insertar |
| Mantener `⌥ Space` | Grabar mientras se mantiene (> 0,3 s); soltar para insertar |
| `⇧ Shift` + detener | Insertar el texto y pulsar **Return** para enviar al instante |
| `⌥ ⇧ V` | Pegar el último dictado en la posición actual del cursor |
| `Esc` | Cancelar la grabación, reconocimiento o escritura en curso |

---

## Cuatro modos offline y motores en la nube

Frazia detecta automáticamente el chip y la memoria de tu Mac y recomienda el mejor modo en **Settings → Recognition**:

| Modo | Ideal para | RAM mín. | Pipeline local |
| --- | --- | --- | --- |
| **Ultra-fast** | Respuestas rápidas y notas breves | 8 GB | Whisper (`Small` / `Large v3 Turbo`) con `whisper.cpp` Metal |
| **Standard** | Dictado diario dejando RAM libre | 8 GB | Whisper `Large v3 Turbo` (+ limpieza `Qwen 3.5 4B` MLX en 16 GB+) |
| **High accuracy** | Correos, documentos y términos técnicos | 8 GB | Whisper `Large v3 Turbo` + limpieza local MLX (`Qwen 3.5` / `Gemma 4`) |
| **Maximum accuracy** | Dictado complejo, nombres y términos bilingües | 16 GB+ | Verificación con dos modelos: Whisper `Large v3 Turbo` + `Gemma 4 E2B Audio` (`llama.cpp`) → `Gemma 4 E4B` MLX |

También puedes conectar opcionalmente **Deepgram** (streaming WebSocket en tiempo real) o **OpenAI / Groq / cualquier API `/audio/transcriptions`** guardando tu clave en el Llavero de macOS. Incluye **14 idiomas + detección automática**, **Palabras personalizadas**, **Silero VAD 6.2.0** para dictados largos y captura directa **CoreAudio `AUHAL`** sin problemas con AirPods.

---

## Instalación

**Requisitos:** macOS 15 Sequoia o posterior en Apple Silicon (M1–M5). *(En macOS 13–14 puedes usar [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11).)*

**Con Homebrew:**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**O descarga directa (DMG / ZIP):** [Último lanzamiento](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest) → arrastra **Frazia.app** a **`/Applications`**.

---

## Compilar desde el código fuente

Requisitos: macOS 15+, Xcode (Swift 6.2) y `cmake` (`brew install cmake`).

```bash
git clone https://github.com/dvoineu/VoiceHelper.git
cd VoiceHelper
./build.sh
open 'build/Frazia Dev.app'
```

Consulta la arquitectura completa, pruebas y solución de problemas en el [README principal en inglés](../README.md) y el [Changelog](../CHANGELOG.md).
