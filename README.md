# VoiceHelper

Голосовой ввод для macOS в том месте, где стоит курсор — аналог [Superwhisper](https://superwhisper.com).
Приложение **VoiceHelper** с иконкой и названием в строке меню: нажали хоткей → говорите → текст вставляется в активное поле (терминал,
редактор, браузер, мессенджер — куда бы ни был направлен фокус).

## Разработка

[Репозиторий](https://github.com/dvoineu/VoiceHelper) ·
[Issues](https://github.com/dvoineu/VoiceHelper/issues) ·
[Project](https://github.com/users/dvoineu/projects/20)

Ошибки, доработки, рефакторинги и вопросы оформляются в GitHub Issues.
Порядок работы для разработчиков и локальных агентов описан в [AGENTS.md](AGENTS.md):
Issue → ветка → pull request → проверка → merge в `main`.

## Возможности

- **Глобальные хоткеи** (работают в любом приложении, фокус не перехватывается):
  - `⌥Space` — начать/остановить диктовку (как в Superwhisper);
  - `Push to talk` — отдельная клавиша: зажали = запись, отпустили = распознать;
  - `Esc` — отменить текущую запись.
- **Окно записи** — «пилюля» с индикатором громкости, таймером и живым текстом,
  появляется рядом с курсором мыши.
- **Три движка распознавания** (переключаются в настройках или прямо из меню):
  - **Local Whisper** — локальные модели whisper.cpp (ggml), инференс на Metal
    (Apple Silicon) или CPU, работает без интернета;
  - **OpenAI-совместимый API** — любой эндпоинт `/audio/transcriptions`
    (OpenAI, Groq, OpenRouter, локальный сервер);
  - **Deepgram** — потоковая передача аудио по WebSocket: текст появляется
    уже во время речи.
- **Вставка текста**: через буфер обмена (⌘V, атомарно, любой Unicode включая
  кириллицу) или «печатью» символов; буфер обмена восстанавливается после вставки.
- **Язык**: автоопределение или 14 языков (русский, английский и др.).
- **Строка меню VoiceHelper**: быстрый старт/стоп, выбор движка и языка, открытие настроек.
- **Проверка моделей**: скачанные файлы проверяются по размеру и SHA-256; ошибки загрузки отображаются в настройках.
- Ключи API хранятся в macOS Keychain, опция «запускать при входе в систему».

## Сборка и запуск

Нужны: macOS 13+, Xcode (Command Line Tools) и `cmake` (`brew install cmake`).

```bash
./build.sh          # соберёт whisper.cpp для macOS 13+, иконку и подписанный .app
open build/VoiceHelper.app
```

При первом запуске:

1. Откройте настройки из меню-бара (иконка с волной) → вкладка **Recognition** →
   скачайте модель (для русского лучше **Small** и больше; **Tiny/Base** — быстрые).
2. Вкладка **Permissions** → разрешите **Microphone** и **Accessibility**
   (без Accessibility текст не вставляется в другие приложения — так же, как у Superwhisper).
3. Нажмите `⌥Space` и скажите фразу — текст появится в активном поле.

## Настройки

| Вкладка | Что настраивается |
|---|---|
| General | язык, способ вставки (⌘V / печать), восстановление буфера обмена, окно записи, автозапуск |
| Recognition | движок (Local Whisper / OpenAI-совместимый API / Deepgram), модели, API-ключи, URL |
| Shortcuts | хоткей диктовки и Push-to-talk (клавиша записывается нажатием) |
| Permissions | статус и выдача разрешений микрофона и Accessibility |

Локальные модели лежат в `~/Library/Application Support/VoiceHelper/Models/`
(можно скопировать туда готовый `ggml-*.bin` вручную). Логи работы — в `~/Library/Logs/VoiceHelper.log`.

## Как это устроено

```
Sources/VoiceHelper/
├── VoiceHelperApp.swift     меню-бар + окно настроек (SwiftUI)
├── AppState.swift           оркестрация: хоткей → запись → распознавание → вставка
├── HotkeyManager.swift      глобальные хоткеи (Carbon RegisterEventHotKey)
├── AudioRecorder.swift      AVAudioEngine → 16 kHz mono float32 (+PCM-чанки для стриминга)
├── WhisperLocalTranscriber  локальный whisper.cpp (C API, Metal)
├── OpenAITranscriber        POST /audio/transcriptions (multipart WAV)
├── DeepgramStream           WebSocket /v1/listen (live interim + финал)
├── TextInjector             вставка в курсор: pasteboard+⌘V или CGEvent-клавиши
├── HUDPanel.swift           плавающее окно записи рядом с курсором
├── ModelStore.swift         каталог и загрузка ggml-моделей
└── SettingsView.swift       вкладки настроек
Vendor/whisper.cpp/          движок (MIT), собирается статическими библиотеками
```

Сборка C-части: `build.sh` собирает whisper.cpp через cmake (Metal с встроенными
шейдерами), SwiftPM линкует готовые `.a` — см. `Package.swift`.

## Отличия от Superwhisper

Реализовано ядро диктовки: хоткеи, push-to-talk, окно записи, локальные модели,
облачные API (включая Deepgram), вставка в курсор, словарь языков, Keychain.
Пока не реализовано (и не требуется для прототипа): «Super Mode» с контекстом
экрана, режимы с промптами и постобработкой LLM, перевод, словарь замен,
встречи и транскрипция файлов, история записей.

## Troubleshooting

- **После пересборки macOS снова спрашивает разрешения** — приложение подписывается
  ad-hoc, подпись меняется при каждой сборке. Для постоянного использования
  подпишите своим сертификатом Developer ID.
- **`⌥Space` не срабатывает, если запущен Superwhisper** — у него такой же хоткей
  по умолчанию. Закройте Superwhisper или назначьте другой хоткей в
  Settings → Shortcuts.
- **Текст не вставляется** — выдайте Accessibility (Settings → Permissions) и
  перезапустите приложение.
- **«Whisper model is not downloaded yet»** — скачайте модель в Settings → Recognition.

## Проверки и безопасная пересборка

```bash
swift test                         # регрессионные тесты Swift
python3 Tests/packaging_test.py     # подпись без сертификата и безопасная замена .app
```

На новых версиях Swift можно явно выбрать исходный сборщик SwiftPM:
`swift test --build-system native`.

Сборка сначала создаёт и проверяет новый пакет во временной папке. Предыдущая
версия сохраняется в `build/backups/`; при ошибке компиляции или подписи она остаётся
на месте. Исходник иконки — `Scripts/generate-icon.swift`, готовые файлы —
`Resources/AppIcon.icns` и `Resources/AppIcon.png`.

Локальную транскрипцию и освобождение Metal можно проверить на комплектном WAV:

```bash
build/VoiceHelper.app/Contents/MacOS/VoiceHelper --transcribe-test Vendor/whisper.cpp/samples/jfk.wav local --model tiny
```

Нужна уже скачанная модель Tiny. Диагностический выбор модели и движка не меняет
настройки приложения. Облачные сервисы в этом примере не используются.

Короткая аппаратная проверка микрофона (350 мс, звук остаётся в памяти и удаляется):

```bash
build/VoiceHelper.app/Contents/MacOS/VoiceHelper --record-test
```

Проверка использует уже выданное разрешение микрофона и не запрашивает новое.
