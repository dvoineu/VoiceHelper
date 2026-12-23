<div align="center">

<img src="../site/assets/icon-192.png" alt="Frazia 应用图标" width="96" height="96">

# Frazia

### 免费、离线优先的 macOS 语音输入工具 — 说话即可在光标处直接输入文字。

在任意 Mac 应用中按下 `⌥ Option + Space`，自然说话，干净准确的文本就会直接插入当前光标位置，且不会抢占窗口焦点。

<p>
  <a href="../README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <a href="README.es.md">Español</a> ·
  <strong>简体中文</strong>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Release&color=2563EB" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% 离线 · 仅驻留内存">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><strong>下载 DMG</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>官方网站</strong></a> ·
  <a href="#视频演示"><strong>3 分钟视频教程</strong></a> ·
  <a href="../CHANGELOG.md"><strong>更新日志</strong></a> ·
  <a href="https://github.com/dvoineu/VoiceHelper/issues"><strong>Issues</strong></a>
</p>

<br>

<img src="screenshots/demo-dictation.gif" alt="Frazia 实时语音输入演示：按下 Option+Space，光标旁出现波形浮窗，自动插入并发送文字" width="840">

</div>

---

## 为什么选择 Frazia？

键盘打字平均约 45 词/分钟，而说话可达约 160 词/分钟。**Frazia** 是一款使用 Swift/SwiftUI 编写的原生 macOS 菜单栏工具，让你可以在 **信息、邮件、Slack、Telegram、浏览器、备忘录、Xcode、VS Code、终端** 等任意可输入文本的地方直接语音输入。

- **免费开源** — 本地识别无需订阅、无需账号、无需 API Key。
- **默认 100% 离线** — 在 Apple Silicon GPU 与神经网络引擎上本地运行 Whisper (`whisper.cpp`)、Qwen3-ASR / Qwen 3.5 (`MLX Swift`) 和 Gemma 4 Audio (`llama.cpp`)。
- **默认不落盘** — 录音仅在识别期间暂存于内存 (RAM)，识别完成后立即清除。
- **不抢占焦点** — 轻量悬浮条紧贴光标显示波形与状态，当前工作窗口始终保持在前台。
- **安全防误插** — 如果你在说话途中切换了窗口或光标进入密码输入框，Frazia 会自动暂停插入并将文本保留在历史记录中。
- **Apple 签名与公证** — 通过 Developer ID 签名与 Apple 公证，内置 Sparkle 2 自动更新（Ed25519 + Apple Designated Requirement 双重校验）。

---

## 视频演示

点击下方封面观看 **3 分钟 1080p 语音教程**（英文配音 + 字幕与章节），涵盖安装、macOS 权限、模型选择、`⌥ Space` 模式、语音命令与历史记录：

<div align="center">

[![观看 Frazia 3 分钟视频教程](screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

**1080p MP4 直链：** [英文视频教程 (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [俄文视频教程 (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4)

</div>

---

## 界面截图与核心功能

<table>
  <tr>
    <td width="50%">
      <img src="screenshots/dictation-hud.png" alt="光标旁的悬浮录音 HUD">
      <p align="center"><strong>光标旁悬浮指示条</strong> — 实时显示音频波形、计时器与状态，不打断当前窗口。</p>
    </td>
    <td width="50%">
      <img src="screenshots/voice-commands.png" alt="语音排版命令">
      <p align="center"><strong>语音排版命令</strong> — 停顿说出 <code>"new line"</code>、<code>"new paragraph"</code>、<code>"send it"</code>（支持英/俄语）。</p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="screenshots/shortcuts-settings.png" alt="快捷键设置页面">
      <p align="center"><strong>灵活快捷键</strong> — 支持轻按/长按合一、切换模式或独立按键，内置冲突检测。</p>
    </td>
    <td width="50%">
      <img src="screenshots/history-window.png" alt="支持搜索的历史记录窗口">
      <p align="center"><strong>历史记录与恢复</strong> — 支持搜索、按状态筛选、再次粘贴/复制或重新识别。</p>
    </td>
  </tr>
</table>

---

## 快捷键速查

<div align="center">
  <img src="screenshots/cheat-sheet.png" alt="Frazia 快捷键速查卡片" width="760">
</div>

| 快捷键 | 功能 |
| --- | --- |
| 轻按 `⌥ Space` | 开始录音；再次轻按停止并在光标处插入文字 |
| 长按 `⌥ Space` | 按住期间录音（> 0.3 秒），松开立即插入 |
| `⇧ Shift` + 停止 | 插入文本后自动按 **Return** 直接发送 |
| `⌥ ⇧ V` | 在当前光标处重新粘贴上一次识别结果 |
| `Esc` | 取消当前录音、识别或剩余输入 |

---

## 四种硬件自适应离线模式与云端引擎

Frazia 会根据你的 Mac 芯片和统一内存自动推荐合适的离线模式（**Settings → Recognition**）：

| 模式 | 适用场景 | 最低内存 | 本地处理链路 |
| --- | --- | --- | --- |
| **Ultra-fast** | 快速回复与简短便签，极低内存占用 | 8 GB | Whisper (`Small` / `Large v3 Turbo`) via `whisper.cpp` Metal |
| **Standard** | 日常语音输入，兼顾速度与可用内存 | 8 GB | Whisper `Large v3 Turbo`（16 GB+ 附加 `Qwen 3.5 4B` MLX 润色） |
| **High accuracy** | 邮件、文档、专业术语与标点整理 | 8 GB | Whisper `Large v3 Turbo` + 本地 MLX 文本润色 (`Qwen 3.5` / `Gemma 4`) |
| **Maximum accuracy** | 复杂术语、数字与多语混合高精度场景 | 16 GB+ | 双模型交叉校验：Whisper `Large v3 Turbo` + `Gemma 4 E2B Audio` (`llama.cpp`) → `Gemma 4 E4B` MLX |

同时可选配置 **Deepgram**（WebSocket 实时流式识别）或 **OpenAI / Groq / 任意 `/audio/transcriptions` 接口**（API Key 安全存储于 macOS 钥匙串）。内置 **14 种语言 + 自动检测**、**自定义词汇**、**Silero VAD 6.2.0** 长录音按停顿切片，以及 **CoreAudio `AUHAL`** 直采（彻底避免 AirPods 蓝牙音频卡顿与 `coreaudiod` 飙升）。

---

## 安装方式

**系统要求：** Apple Silicon (M1–M5) + **macOS 15 Sequoia 及以上**。*(macOS 13–14 用户可下载 [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11)。)*

**通过 Homebrew 安装：**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**或直接下载 DMG / ZIP：** 前往 [**Releases**](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest) 下载签名公证版安装包，将 **Frazia.app** 拖入 **`/Applications`** 即可使用。

---

## 从源码构建

需要：macOS 15+ (Apple Silicon)、Xcode (Swift 6.2) 和 `cmake` (`brew install cmake`)。

```bash
git clone https://github.com/dvoineu/VoiceHelper.git
cd VoiceHelper
./build.sh
open 'build/Frazia Dev.app'
```

完整架构说明、测试命令与故障排查请参阅 [英文主 README](../README.md) 及 [CHANGELOG.md](../CHANGELOG.md)。
