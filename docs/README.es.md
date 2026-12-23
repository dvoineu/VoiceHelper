<div align="center">

<img src="../site/assets/icon-192.png" alt="Icono de Frazia" width="96" height="96">

# Frazia

### Dictado por voz gratuito y offline para Mac — el texto aparece justo en tu cursor.

Pulsa `⌥ Option + Space` en cualquier app, habla con naturalidad y el texto limpio se inserta donde estás escribiendo — sin cambiar de ventana y sin salir de tu Mac.

<p>
  <a href="../README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <strong>Español</strong> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Download&color=2563EB" alt="Última versión"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% Offline · solo RAM">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-MIT-64748B" alt="Licencia MIT"></a>
</p>

<p>
  <a href="#instalación"><strong>Instalar</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>Sitio web</strong></a> ·
  <a href="#video-guía"><strong>Video (3 min)</strong></a> ·
  <a href="../CHANGELOG.md"><strong>Changelog</strong></a> ·
  <a href="DEVELOPMENT.md"><strong>Para desarrolladores</strong></a>
</p>

<br>

<img src="screenshots/demo-dictation.gif" alt="Demostración de dictado en vivo de Frazia: pulsa Option+Space, habla y el texto aparece en el cursor" width="840">

</div>

---

## Instalación

Requiere **macOS 15 Sequoia o posterior** en **Apple Silicon (M1–M5)**. Firmada y notarizada por Apple.

**Opción 1 — Homebrew (recomendada):**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**Opción 2 — Descarga directa:**

Descarga el último **[DMG o ZIP de Frazia](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest)**, arrastra **Frazia.app** a **Aplicaciones** y ábrela.

> **Actualizaciones:** Usa **Check for Updates…** desde la barra de menús (o `brew upgrade --cask frazia`) — tus permisos, atajos, modelos y ajustes se conservan intactos.
> *(¿Usas macOS 13–14? Instala la versión notarizada [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11).)*

---

## ¿Por qué Frazia?

Escribir promedia ~45 palabras por minuto; hablar, ~160. **Frazia** vive discretamente en la barra de menús de macOS y te permite dictar directamente en **Mensajes, Mail, Slack, Telegram, Chrome, Notas, Xcode, VS Code y Terminal**.

- **Totalmente gratuita y de código abierto** — sin suscripción, sin cuenta y sin clave API.
- **100 % offline por defecto** — se ejecuta localmente en Apple Silicon con puntuación y limpieza automática en el dispositivo.
- **Sin guardar audio por defecto** — tu voz solo vive en memoria RAM durante el reconocimiento y se borra al instante.
- **Nunca roba el foco** — una onda compacta aparece junto al cursor mientras tu ventana activa permanece al frente.
- **Inserción segura** — si cambias de ventana o entras en un campo de contraseña, Frazia detiene la inserción, guarda el texto en el Historial y restaura tu portapapeles automáticamente.
- **Pensada para el día a día en Mac** — funciona con fiabilidad con AirPods y micrófonos externos, soporta **14 idiomas + detección automática** y **Palabras personalizadas**.

---

## Video guía

Mira el **recorrido narrado de 3 minutos en 1080p** (en inglés con capítulos y subtítulos) sobre instalación, permisos de macOS, modos, atajos, comandos de voz e Historial:

<div align="center">

[![Ver video guía de 3 minutos de Frazia](screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

[MP4 en inglés (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [MP4 en ruso (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4) · [Demo interactiva web](https://dvoineu.github.io/Frazia/)

</div>

---

## Cómo usarla

1. **Completa la configuración guiada de 3 pasos** al abrirla por primera vez (**Acceso → Reconocimiento → Prueba de dictado**) — Frazia te guía directo en Ajustes del Sistema para activar Micrófono y Accesibilidad.
2. **Pulsa `⌥ Space` en cualquier app** — toca una vez para iniciar y otra para insertar, o mantén pulsado como un walkie-talkie y suelta para insertar.
3. **Formatea o envía sin manos** — mantén `⇧ Shift` al detener para pulsar **Return** automáticamente, o usa comandos de voz (`"new line"`, `"new paragraph"`, `"send it"`).

| Atajo | Acción |
| --- | --- |
| Pulsar `⌥ Space` | Iniciar grabación; pulsar de nuevo para detener e insertar |
| Mantener `⌥ Space` | Grabar mientras se mantiene; soltar para insertar |
| `⇧ Shift` + detener | Insertar el texto y pulsar **Return** para enviar al instante |
| `⌥ ⇧ V` | Pegar el último dictado en la posición actual del cursor |
| `Esc` | Cancelar grabación o reconocimiento sin insertar |

<div align="center">
  <img src="screenshots/demo-voice-commands.gif" alt="Demostración de comandos de voz: new line y new paragraph dan formato en vivo" width="760">
</div>

---

## Interfaz

<table>
  <tr>
    <td width="50%">
      <img src="screenshots/shortcuts-settings.png" alt="Ajustes de atajos de Frazia">
      <p align="center"><strong>Atajos</strong> — elige Pulsar o mantener, Alternar o teclas separadas con detección de conflictos.</p>
    </td>
    <td width="50%">
      <img src="screenshots/history-window.png" alt="Ventana de Historial con búsqueda, Pegar y Copiar">
      <p align="center"><strong>Historial</strong> — busca dictados anteriores, filtra errores o pendientes y vuelve a pegar, copiar o reconocer.</p>
    </td>
  </tr>
</table>

---

## Modos offline y nube opcional

Frazia detecta tu Mac automáticamente y destaca **Recommended for your Mac** en **Settings → Recognition**:

| Modo | Ideal para | Memoria |
| --- | --- | --- |
| **Ultra-fast** | Respuestas rápidas y notas breves | 8 GB+ |
| **Standard** | Dictado diario dejando abundante RAM libre | 8 GB+ |
| **High accuracy** | Correos, documentos, puntuación y limpieza de muletillas | 8 GB+ |
| **Maximum accuracy** | Términos técnicos, números y dictado bilingüe (doble modelo) | 16 GB+ |

Funciona localmente con **Whisper**, limpieza en dispositivo **MLX** y **Gemma 4 Audio**. Opcionalmente puedes conectar **Deepgram** (streaming en tiempo real) u **OpenAI / Groq** usando tu propia clave guardada en el Llavero de macOS.

---

## Privacidad

- **Tu audio no sale del Mac:** los modos offline no usan internet y, por defecto, las grabaciones solo viven en RAM y se borran al terminar el reconocimiento.
- **Historial cifrado opcional:** si activas el historial de 24 horas o 7 días, se cifra localmente con una clave en el Llavero de macOS.
- **Analítica transparente:** las versiones oficiales envían contadores mínimos sin datos personales (visitas, descargas, inicio, resultado del dictado) a PostHog EU con IP anonimizada. **Nunca se recopila audio, texto, portapapeles, nombres de apps ni claves.** Más info: [analytics-contract.md](analytics-contract.md).

---

<details>
<summary><strong>Preguntas frecuentes y solución de problemas</strong></summary>

- **¿Por qué pide permiso de Accesibilidad?** macOS exige Accesibilidad a cualquier app que localice el cursor e inserte texto en otra ventana. Sin él, puedes seguir dictando y copiar desde el Historial.
- **No se inserta texto tras actualizar:** abre **Settings → General → Access** y pulsa **Reset & Request Again…** para refrescar el permiso.
- **`⌥ Space` no responde:** otra app (como Superwhisper) puede estar usando ese atajo; cámbialo en **Settings → Shortcuts**.

</details>

---

## Para desarrolladores

¿Quieres compilar desde el código fuente, explorar la arquitectura Swift/MLX/Whisper o contribuir?

- **[Guía de desarrollo (EN)](DEVELOPMENT.md)** — `./build.sh`, estructura del proyecto, pruebas, flags de diagnóstico y límites técnicos
- **[Contribuir](../CONTRIBUTING.md)** · **[Seguridad](../SECURITY.md)** · **[Discussions](https://github.com/dvoineu/VoiceHelper/discussions)** · **[Changelog](../CHANGELOG.md)** · **[Licencia MIT](../LICENSE)**
