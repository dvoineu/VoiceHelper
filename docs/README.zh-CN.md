<div align="center">

<img src="../site/assets/icon-192.png" alt="Frazia 应用图标" width="96" height="96">

# Frazia

### 免费、离线的 Mac 语音输入工具 — 说话即可在光标处直接输入文字。

在任意应用中按下 `⌥ Option + Space`，自然说话，干净准确的文本就会直接插入当前光标位置 — 无需切换窗口，语音全程留在本地 Mac。

<p>
  <a href="../README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="README.de.md">Deutsch</a> ·
  <a href="README.es.md">Español</a> ·
  <strong>简体中文</strong>
</p>

<p>
  <a href="https://github.com/dvoineu/VoiceHelper-downloads/releases/latest"><img src="https://img.shields.io/github/v/release/dvoineu/VoiceHelper-downloads?label=Download&color=2563EB" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B_Sequoia-0071E3?logo=apple&logoColor=white" alt="macOS 15+ Sequoia">
  <img src="https://img.shields.io/badge/Apple_Silicon-M1%E2%80%93M5-111827" alt="Apple Silicon M1–M5">
  <img src="https://img.shields.io/badge/Privacy-100%25_Offline_%C2%B7_RAM_Only-16A34A" alt="100% 离线 · 仅驻留内存">
  <a href="https://github.com/dvoineu/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-dvoineu%2Ftap%2Ffrazia-F59E0B?logo=homebrew&logoColor=white" alt="Homebrew Cask"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-MIT-64748B" alt="MIT 许可证"></a>
</p>

<p>
  <a href="#安装"><strong>安装</strong></a> ·
  <a href="https://dvoineu.github.io/Frazia/"><strong>官方网站</strong></a> ·
  <a href="#视频教程"><strong>3 分钟视频</strong></a> ·
  <a href="../CHANGELOG.md"><strong>更新日志</strong></a> ·
  <a href="DEVELOPMENT.md"><strong>开发者文档</strong></a>
</p>

<br>

<img src="screenshots/demo-dictation.gif" alt="Frazia 实时语音输入演示：按下 Option+Space，光标旁出现波形浮窗，自动插入并发送文字" width="840">

</div>

---

## 安装

需要 **Apple Silicon (M1–M5)** 与 **macOS 15 Sequoia 及以上**。已通过 Apple 签名与公证。

**方式一 — Homebrew（推荐）：**

```bash
brew tap dvoineu/tap && brew install --cask frazia
```

**方式二 — 直接下载：**

下载最新版 **[Frazia DMG 或 ZIP](https://github.com/dvoineu/VoiceHelper-downloads/releases/latest)**，将 **Frazia.app** 拖入 **应用程序 (Applications)** 即可运行。

> **更新：** 点击菜单栏图标中的 **Check for Updates…**（或运行 `brew upgrade --cask frazia`），权限、快捷键、模型和设置都会完整保留。
> *（macOS 13–14 用户可下载公证旧版 [`v1.1-build.11`](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11)。）*

---

## 为什么选择 Frazia？

键盘打字平均约 45 词/分钟，而说话可达约 160 词/分钟。**Frazia** 静默常驻 macOS 菜单栏，可在 **信息、邮件、Slack、Telegram、Chrome、备忘录、Xcode、VS Code、终端** 等任意输入框直接语音输入。

- **完全免费开源** — 无需订阅、无需账号、无需 API Key。
- **默认 100% 离线** — 在 Apple Silicon GPU 上本地运行，自动整理标点与口语停顿。
- **默认不落盘** — 音频仅在识别时暂存于内存 (RAM)，识别完成后立即销毁。
- **不抢占焦点** — 轻量波形浮条紧贴光标显示，当前工作窗口始终保持在前台。
- **安全防误插** — 中途切换窗口或光标进入密码框时会自动暂停插入并保存至历史记录，同时自动恢复你的剪贴板。
- **贴合 Mac 日常体验** — 与 AirPods 及外接麦克风稳定配合，支持 **14 种语言 + 自动检测** 和 **自定义词汇**。

---

## 视频教程

点击观看 **3 分钟 1080p 语音演示**（英文配音，含章节与字幕），涵盖安装、macOS 权限、模式选择、快捷键、语音命令与历史记录：

<div align="center">

[![观看 Frazia 3 分钟视频教程](screenshots/video-guide-en.png)](https://dvoineu.github.io/Frazia/#video)

[英文 MP4 (3:12)](https://dvoineu.github.io/Frazia/media/frazia-guide-en-dav-v4.mp4) · [俄文 MP4 (3:21)](https://dvoineu.github.io/Frazia/media/frazia-guide-ru-dav-v4.mp4) · [网页交互演示](https://dvoineu.github.io/Frazia/)

</div>

---

## 使用方法

1. **完成首次启动的 3 步引导**（**权限 → 识别 → 试说**）— Frazia 会引导你直接在系统设置中开启麦克风与辅助功能。
2. **随时随地按 `⌥ Space`** — 轻按一次开始、再按一次插入；也可像对讲机一样按住说话、松开立即插入。
3. **免手排版与发送** — 停止时按住 `⇧ Shift` 即可自动回车发送，或直接说出语音命令（`"new line"`、`"new paragraph"`、`"send it"`）。

| 快捷键 | 功能 |
| --- | --- |
| 轻按 `⌥ Space` | 开始录音；再次轻按停止并在光标处插入 |
| 长按 `⌥ Space` | 按住期间录音；松开立即插入 |
| `⇧ Shift` + 停止 | 插入文本后自动按 **Return** 直接发送 |
| `⌥ ⇧ V` | 在当前光标处重新粘贴上一次识别结果 |
| `Esc` | 取消当前录音或识别且不插入文本 |

<div align="center">
  <img src="screenshots/demo-voice-commands.gif" alt="语音命令演示：说出 new line 和 new paragraph 实时排版" width="760">
</div>

---

## 界面预览

<table>
  <tr>
    <td width="50%">
      <img src="screenshots/shortcuts-settings.png" alt="Frazia 快捷键设置">
      <p align="center"><strong>快捷键</strong> — 支持轻按/长按合一、切换模式或独立按键，内置冲突检测。</p>
    </td>
    <td width="50%">
      <img src="screenshots/history-window.png" alt="支持搜索的历史记录窗口">
      <p align="center"><strong>历史记录</strong> — 搜索过往记录、筛选未插入或错误条目，随时粘贴、复制或重新识别。</p>
    </td>
  </tr>
</table>

---

## 离线模式与可选云端引擎

Frazia 会自动识别你的 Mac 芯片与内存，并在 **Settings → Recognition** 中标出 **Recommended for your Mac**：

| 模式 | 适用场景 | 内存要求 |
| --- | --- | --- |
| **Ultra-fast** | 快速回复与简短便签 | 8 GB+ |
| **Standard** | 日常语音输入，保留充裕可用内存 | 8 GB+ |
| **High accuracy** | 邮件、文档、自动标点与去除口语冗余 | 8 GB+ |
| **Maximum accuracy** | 专业术语、数字与双语混合（双模型交叉校验） | 16 GB+ |

本地由 **Whisper**、**MLX** 文本润色与 **Gemma 4 Audio** 驱动。如需云端识别，也可在 macOS 钥匙串中配置自己的 **Deepgram**（实时流式）或 **OpenAI / Groq** API Key。

---

## 隐私保护

- **语音留在本地 Mac：** 离线模式完全无需联网，默认录音仅存于内存并在识别完成后立即清除。
- **可选加密历史记录：** 开启 24 小时或 7 天历史记录后，本地文件会通过 macOS 钥匙串中的密钥进行加密。
- **透明的使用统计：** 官方签名版仅向 PostHog EU 发送极简非个人计数事件（访问、下载、启动、识别结果分类）并启用 IP 匿名化，**绝不收集语音、识别文本、剪贴板内容、应用名或密钥。** 详见 [analytics-contract.md](analytics-contract.md)。

---

<details>
<summary><strong>常见问题与排查</strong></summary>

- **为什么需要“辅助功能”权限？** macOS 要求定位光标并向其他窗口插入文字的应用必须获得辅助功能权限。未开启时仍可语音识别并从历史记录复制。
- **更新后无法自动插入文字：** 打开 **Settings → General → Access**，点击 **Reset & Request Again…** 刷新权限即可。
- **`⌥ Space` 无反应：** 可能与其他工具（如 Superwhisper）快捷键冲突，请在 **Settings → Shortcuts** 中修改。

</details>

---

## 开发者文档

想从源码构建、了解 Swift / MLX / Whisper 架构、运行测试或参与贡献？

- **[开发者指南 (EN)](DEVELOPMENT.md)** — `./build.sh` 构建说明、项目结构、测试、诊断参数与技术限制
- **[参与贡献](../CONTRIBUTING.md)** · **[安全政策](../SECURITY.md)** · **[讨论区](https://github.com/dvoineu/VoiceHelper/discussions)** · **[更新日志](../CHANGELOG.md)** · **[MIT 许可证](../LICENSE)**
