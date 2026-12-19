# Changelog

[English](#english) · [Русский](#русский)

## English

### Frazia 1.2.4 (16)

- **Guided Accessibility setup right in System Settings:** Clicking **Allow…** now animates the permission card directly into the bottom of **System Settings** with a draggable **Frazia** pill you can drop straight onto the list above, plus a **Back (`<`)** button to return to Frazia and an automatic fallback to reset an outdated entry if needed.
- **Unified Access screen in Onboarding and Settings:** Onboarding is now streamlined from four steps to three (**Access → Recognition → Try dictation**) with Microphone and Accessibility cards side by side and a compact inline microphone check; **Settings → General → Access** and the Settings banner use the same guided permission cards.
- **Smoother permission handoff:** Frazia keeps both windows visible side by side when System Settings overlaps, honors **Reduce Motion**, and automatically returns focus to Frazia as soon as access is granted.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.4-build.16).

### Frazia 1.2.3 (15)

- **Reliable long dictations with Gemma 4 Audio:** Multi-minute recordings are now automatically split on natural pauses (with a safe 28-second ceiling per chunk) strictly in memory, preventing context overflows or stalls without writing temporary audio files to disk.
- **Lower peak memory on 8 GB Macs:** Local speech models are now automatically unloaded before on-device text cleanup runs during live dictation, and two-model cross-checking trims silence only once.
- **Pinned and fully verified model downloads:** All offline speech and text-cleanup models now pull from immutable Hugging Face commits with integrity verification for both weights and tokenizer/config files, plus instant download cancellation.
- **More resilient local engine lifecycle:** The bundled local audio server now binds an ephemeral loopback port without race conditions, drains logs safely, and exits cleanly with the app.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.3-build.15).

### Frazia 1.2.2 (14)

- **Visible model downloads from the overlay:** Starting a missing-model download from the HUD now runs through the active recognition mode (or shows a dedicated progress bar with **Cancel** for standalone downloads), so other modes are never locked without visible progress.
- **Live disk usage and storage cleanup:** **Storage used** and **Remove Unused** now read files on disk directly and refresh when returning to **Settings → Recognition**, preventing stale totals after external file changes.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.2-build.14).

### Frazia 1.2.1 (13)

- **Cleaner in-app update notes:** **Check for Updates…** now shows release notes only in your macOS language, without internal verification details or raw checksums.
- Includes all **Frazia 1.2** features (four hardware-aware offline recognition modes, on-device text cleanup and two-model cross-check, one-click downloads and **Remove Unused**, **Custom words**, pause-aligned long dictation). Requires **macOS 15 Sequoia or later** on Apple Silicon.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.1-build.13).

### Frazia 1.2 (12)

- **Four offline modes matched to your Mac:** **Ultra-fast**, **Standard**, **High accuracy**, and **Maximum accuracy** (two-model cross-check, 16 GB+ RAM), with **Recommended for your Mac** guidance and quick switching in **Settings → Recognition** and the menu bar.
- **On-device text cleanup and two-model cross-check:** Built-in offline refinement fixes punctuation and typos directly on your Mac, with selectable **Fix errors and punctuation** or **Remove fillers and polish** styles; **Maximum accuracy** cross-checks complex speech with two models.
- **One-click downloads and storage cleanup:** Shows exact download size and estimated memory usage, downloads all required models sequentially, and frees disk space anytime with **Remove Unused** without affecting your active mode.
- **Custom words and better long dictation:** Added **Settings → Recognition → Custom words**, pause-aligned splitting with silence trimming for long recordings, automatic memory release between steps on 8 GB Macs, and idle model unloading after 5 minutes. Requires **macOS 15 Sequoia or later** on Apple Silicon.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2-build.12).

### Frazia 1.1 (11)

- Added built-in verified updates powered by Sparkle 2: use **Check for Updates…** in the menu bar icon or configure **Settings → General → Updates** (`Stable` or `Beta` channels, optional automatic daily checks with anonymous profile sharing disabled).
- Every update archive is signed with Ed25519 and re-validated against the running Apple Developer ID Designated Requirement (`teamIdentifier` + `dev.voicehelper.VoiceHelper`) before swapping `Frazia.app` in place, keeping Accessibility permission, settings, Keychain keys, and Whisper models intact.
- Gentle menu bar indicator avoids stealing focus during background update checks, and app relaunch is deferred until active dictation finishes.
- Builds `1.1 (10)` and earlier do not include built-in updates; update once via DMG, ZIP, or `brew upgrade --cask frazia`.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11).

### Frazia 1.1 (10)

- Usage analytics now runs automatically in the production app without a consent prompt, including after an upgrade with a previously saved refusal. Audio and dictation text are not included.
- Existing installation identities are preserved across updates, so restarting or upgrading does not repeat the first-observed event.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.10).

### Frazia 1.1 (9)

- Replaced `AVAudioEngine` with a direct input-only CoreAudio `AUHAL` backend so recording with Bluetooth headsets (such as AirPods Pro) or separate microphones alongside virtual audio drivers (Teams, Zoom, Virtual Desktop) never creates Aggregate Devices, spikes `coreaudiod` CPU, or freezes the app.
- Moved microphone enumeration and capture startup off the main thread with bounded timeouts (`AudioHardwareDeadline`), keeping the menu bar icon, `⌥ Space`, `Esc` cancellation, and Quit responsive even if an audio driver stalls.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.9).

### Frazia 1.1 (8)

- Accessibility permission stays saved across official updates; local development builds now use a separate `Frazia Dev` bundle identifier so they do not reset Accessibility for the installed app.
- Added **Reset & Request Again…** in setup and **Settings → General** to clear outdated macOS Accessibility entries in one click, plus a warning when running outside `/Applications`.
- Cloud API keys and encrypted dictation keys recover cleanly in Keychain without repeated system prompts if a code signature changes.
- Dictation overlay and fallback action buttons (Copy / Open Accessibility Settings) always stay inside `NSScreen.visibleFrame` near screen edges, across multi-monitor setups, and with longer localized labels.
- Added Homebrew tap installation and updates (`brew tap dvoineu/tap && brew install --cask frazia`).

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.8).

### Frazia 1.1 (6)

- Optional usage analytics (off until enabled in Settings; audio and dictated text are never included).

[Release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.6).

### Frazia 1.1 (5)

VoiceHelper is now Frazia. Quit VoiceHelper and remove the old app from Applications before installing Frazia. Your settings, saved dictations, models and API keys use their existing locations.

### 1.1 (4) — 2026-11-01

- New setup window guides you through microphone access, Accessibility, recognition and a trial dictation.
- Close setup and resume at the same step, or skip it and return from the menu or General settings.
- Check your shortcut and confirm a phrase was inserted in the trial field before finishing setup. The trial does not send Return.
- See model sizes and available disk space before downloading. Try dictation while the selected model downloads; recognition waits until it is ready.
- API key checks follow the current key and server, so an outdated result cannot confirm a changed key.
- Existing settings, API keys, downloaded models and storage preferences are preserved. Users who have not completed or skipped setup will see it after updating.

[Download and full release notes](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.4).

### 1.1 (3)

First public Developer ID signed and Apple notarized DMG/ZIP for Apple Silicon, with English and Russian interface languages.

[Previous release](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.3).

## Русский

### Frazia 1.2.4 (16)

- **Интерактивная выдача доступа прямо в Системных настройках:** при нажатии **«Разрешить…»** карточка доступа плавно переносится в нижнюю часть **Системных настроек** с перетаскиваемой таблеткой **Frazia**, которую можно сразу перетащить в список выше, а также с кнопкой возврата **`<`** и автоматической подсказкой сброса устаревшей записи при необходимости.
- **Единый экран «Доступ» в онбординге и Настройках:** онбординг сокращён с четырёх шагов до трёх (**Доступ → Распознавание → Пробная диктовка**) с обеими карточками разрешений на одном экране и компактной проверкой микрофона; тот же перенос работает из **Настройки → Основное → Доступ** и верхнего баннера настроек.
- **Аккуратный возврат в приложение:** Frazia раздвигает окна рядом, если Системные настройки открылись поверх, учитывает системный режим **Уменьшение движения** и автоматически возвращает фокус в Frazia сразу после выдачи доступа.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.4-build.16).

### Frazia 1.2.3 (15)

- **Надёжные длинные диктовки на Gemma 4 Audio:** многоминутные записи теперь автоматически делятся по естественным паузам (с безопасным лимитом 28 секунд на фрагмент) строго в памяти без временных файлов на диске.
- **Меньше пиковое потребление памяти на Mac с 8 GB RAM:** локальные модели распознавания теперь автоматически выгружаются перед локальной правкой текста во время диктовки, а при сверке двумя моделями тишина обрезается только один раз.
- **Зафиксированные и полностью проверяемые загрузки моделей:** все офлайн-модели распознавания и правки текста теперь скачиваются с неизменяемых ревизий Hugging Face с проверкой целостности весов, конфигурации и токенизатора, а отмена загрузки срабатывает мгновенно.
- **Более стабильная работа встроенного локального сервера:** аудиосервер теперь автоматически выбирает свободный локальный порт без конфликтов, безопасно читает логи и гарантированно завершается вместе с приложением.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.3-build.15).

### Frazia 1.2.2 (14)

- **Видимая загрузка моделей из оверлея:** запуск загрузки отсутствующей модели из HUD теперь идёт через активный режим распознавания (а для одиночных загрузок показывается отдельная строка прогресса с кнопкой **«Отменить»**), поэтому другие режимы больше не блокируются без видимого прогресса.
- **Актуальный подсчёт места на диске и очистки:** **«Занято на диске»** и **«Удалить лишние»** теперь проверяют файлы на диске напрямую и обновляются при возврате в **Настройки → Распознавание**, без устаревших значений после удаления файлов в Finder.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.2-build.14).

### Frazia 1.2.1 (13)

- **Чистое окно обновлений на вашем языке:** в **«Проверить обновления…»** теперь показывается только список изменений на языке вашей macOS — без служебных отчётов о проверках и контрольных сумм.
- Включает все возможности **Frazia 1.2** (четыре офлайн-режима под ваш Mac, локальная правка текста и сверка двумя моделями, загрузка в один клик и кнопка **«Удалить лишние»**, **Словарь терминов**, деление длинных записей по паузам). Требуется **macOS 15 Sequoia и новее** на Apple Silicon.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2.1-build.13).

### Frazia 1.2 (12)

- **Четыре готовых офлайн-режима под ваш Mac:** **Ультрабыстрый**, **Сбалансированный**, **Высокая точность** и **Максимальная точность** (сверка двумя моделями, для Mac с 16 ГБ RAM и выше), с бейджем **«Рекомендуем для вашего Mac»** и переключением в **Настройки → Распознавание** или прямо из меню-бара.
- **Локальная правка текста и сверка двумя моделями:** встроенная офлайн-правка исправляет пунктуацию и опечатки прямо на Mac; доступны стили **«Исправлять ошибки и пунктуацию»** и **«Убирать паузы и слова-паразиты»**, а режим **«Максимальная точность»** сверяет сложные фразы двумя моделями.
- **Загрузка режимов в один клик и очистка диска:** перед скачиванием виден точный объём загрузки и ориентировочный расход памяти, нужные модели скачиваются по очереди, а кнопка **«Удалить лишние»** освобождает место на диске без затрагивания активного режима.
- **Словарь терминов и улучшенная длинная диктовка:** добавлен **Словарь терминов** (**Настройки → Распознавание**), деление длинных записей по естественным паузам с обрезкой тишины, автоматическое освобождение памяти между этапами на Mac с 8 ГБ RAM и выгрузка моделей через 5 минут простоя. Требуется **macOS 15 Sequoia и новее** на Apple Silicon.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.2-build.12).

### Frazia 1.1 (11)

- Добавлено встроенное проверяемое обновление через Sparkle 2: выберите **«Проверить обновления…»** в меню строки статуса или настройте **Настройки → Основное → Обновления** (каналы `Стабильный` / `Бета`, ежедневная автопроверка без отправки профиля системы).
- Каждый пакет обновления подписан Ed25519 и дополнительно проверяется по Apple Developer ID Designated Requirement (`teamIdentifier` + `dev.voicehelper.VoiceHelper`) перед заменой `Frazia.app` на месте — «Универсальный доступ», настройки, ключи в Связке ключей и модели Whisper сохраняются.
- Фоновая проверка мягко отмечает наличие обновления в строке меню без перехвата фокуса, а перезапуск откладывается до завершения активной диктовки.
- Сборки `1.1 (10)` и старше не имеют встроенного обновления: обновитесь один раз через DMG, ZIP или `brew upgrade --cask frazia`.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.11).

### Frazia 1.1 (10)

- Аналитика использования теперь включена автоматически в production-приложении без запроса согласия, в том числе после обновления с ранее сохранённым отказом. Аудио и текст диктовок не передаются.
- При обновлении сохраняется идентификатор установки: перезапуск и обновление не создают повторного события первого наблюдаемого запуска.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.10).

### Frazia 1.1 (9)

- Заменён `AVAudioEngine` на прямой input-only захват CoreAudio `AUHAL`: запись с Bluetooth-наушников (например, AirPods Pro) и отдельных микрофонов при установленных виртуальных драйверах (Teams, Zoom, Virtual Desktop) больше не создаёт Aggregate Device, не раскручивает CPU `coreaudiod` и не блокирует приложение.
- Опрос микрофонов и старт записи вынесены с главного потока с жёсткими таймаутами (`AudioHardwareDeadline`): иконка в строке меню, `⌥ Пробел`, отмена по `Esc` и выход из приложения остаются мгновенными даже при зависшем аудиодрайвере.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.9).

### Frazia 1.1 (8)

- Разрешение «Универсальный доступ» сохраняется при официальных обновлениях; локальные сборки разработки используют отдельный идентификатор `Frazia Dev` и не сбрасывают доступ установленного приложения.
- В мастере настройки и разделе **Настройки → Основное** добавлена кнопка **«Сбросить и запросить заново…»** для очистки устаревшей записи «Универсального доступа» в один клик, а также предупреждение при запуске вне папки «Программы».
- Облачные API-ключи и ключи шифрования истории корректно пересохраняются в Связке ключей без зависаний и повторных запросов при смене подписи.
- Окно диктовки и кнопки действий («Скопировать», «Открыть настройки Универсального доступа») гарантированно помещаются в видимую область экрана у краёв дисплея, на нескольких мониторах и с длинными русскими подписями.
- Добавлена установка и обновление через Homebrew (`brew tap dvoineu/tap && brew install --cask frazia`).

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.8).

### Frazia 1.1 (6)

- Необязательная аналитика использования (выключена по умолчанию; аудио и текст диктовок никогда не передаются).

[Описание выпуска](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.6).

### Frazia 1.1 (5)

VoiceHelper теперь называется Frazia. Перед установкой завершите VoiceHelper и уберите старое приложение из «Программ». Frazia использует прежние настройки, историю диктовок, модели и API-ключи.

### 1.1 (4) — 2026-11-01

- Новый мастер проводит через доступ к микрофону, универсальный доступ, выбор распознавания и пробную диктовку.
- Закройте мастер и продолжите с того же шага или пропустите настройку и вернитесь из меню либо основного раздела настроек.
- Проверьте сочетание клавиш и вставку фразы в пробное поле перед завершением настройки. После пробы клавиша Return не нажимается.
- До загрузки видны размер модели и свободное место на диске. Пробу можно начать во время загрузки выбранной модели; распознавание дождётся её окончания.
- Проверка API-ключа учитывает текущий ключ и сервер: устаревший ответ не подтверждает изменённый ключ.
- Настройки, API-ключи, скачанные модели и режим хранения сохраняются. После обновления мастер появится у тех, кто ещё не завершил и не пропустил настройку.

[Скачать и прочитать полное описание](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.4).

### 1.1 (3)

Первый публичный выпуск DMG/ZIP для Apple Silicon с подписью Developer ID, нотарификацией Apple, русским и английским интерфейсом.

[Предыдущий выпуск](https://github.com/dvoineu/VoiceHelper-downloads/releases/tag/v1.1-build.3).
