# Бесплатный выпуск Frazia через сайт

Этот процесс относится к Issue #15 и прямому распространению. Он сохраняет
Bundle ID `dev.voicehelper.VoiceHelper` и текущую Accessibility-интеграцию.
Sandbox-прототип и Mac App Store pipeline сюда не входят. Публикация файлов,
теги и GitHub Releases скриптом не выполняются.

Чтобы локальная разработка не сбивала TCC-запись Accessibility у установленного
`/Applications/Frazia.app`, в `build.sh` и `Scripts/sign-app.sh` разделены три режима:

- `dev` (по умолчанию): собирает `build/Frazia Dev.app` с `CFBundleIdentifier = dev.voicehelper.VoiceHelper.dev` и отказывается подписывать production Bundle ID через `Apple Development` или `ad-hoc`.
- `local-release`: собирает локальный `build/Frazia.app` с `dev.voicehelper.VoiceHelper`, но требует валидный сертификат **Developer ID Application** (`--options runtime --timestamp=none`, без нотаризации).
- `release`: полный нотаризованный выпуск через `Scripts/release.py` (ниже).

Резервные копии при пересборке архивируются в `build/backups/*.app.zip`, чтобы на диске не оставались распакованные дубликаты `.app` с одинаковым Bundle ID.

## Предварительная настройка на Mac сборки

Нужны Xcode/Command Line Tools, Python 3, cmake и доступ к Apple Developer.
Сертификат **Developer ID Application** должен иметь закрытый ключ в доступном
Keychain и отображаться среди valid identities:

```sh
security find-identity -v -p codesigning
```

Apple Development, Apple Distribution, Developer ID Installer, сертификат без
закрытого ключа, просроченный сертификат и ad-hoc для этого выпуска не подходят.
Если сертификат уже есть на другом Mac, перенесите его с закрытым ключом через
защищённую резервную копию и импортируйте локально. Пароль резервной копии вводите
на Mac; не сохраняйте `.p12`, `.p8`, пароли и ключи в репозитории или чате.

Для notarization используется **существующий профиль notarytool в Keychain**.
Если его нужно создать заново, можно выполнить локально:

```sh
xcrun notarytool store-credentials VoiceHelper \
  --apple-id '<ваш Apple ID>' --team-id '<ваш Team ID>'
```

Введите app-specific password в интерактивном запросе инструмента. Скрипт релиза
не принимает пароли/API-ключи; получает только имя профиля. Допустим и профиль,
ранее созданный с App Store Connect API key. Повторная регистрация аккаунта не нужна.

Настройте несекретные имена локально, затем проверьте доступ:

```sh
export VOICEHELPER_SIGN_ID='Developer ID Application: Your Name (TEAMID)'
export VOICEHELPER_NOTARY_PROFILE='VoiceHelper'
python3 Scripts/release.py check
```

Вместо имени signing identity можно указать её SHA-1 fingerprint. Preflight
проверяет точное совпадение с валидной Developer ID Application identity и доступ
к нотариальному сервису через заданный профиль. Он не печатает историю заявок.

## Сборка и проверка

Если сертификат уже доступен, а профиль notarization ещё настраивается, можно
сначала собрать подписанный кандидат без отправки Apple:

```sh
python3 Scripts/release.py prepare --version 1.1 --build-number 5
```

Он останется в workspace `.work-*`; готовым релизом он не считается. После
настройки профиля выполните `resume` для указанного workspace — повторная сборка
не нужна. Команда `release` ниже сразу выполняет обе стадии.

Рабочее дерево должно быть чистым; изменения должны быть на Issue-ветке и
зафиксированы коммитом. Версия и номер сборки задаются явно. Пример кандидата:

```sh
python3 Scripts/release.py release --version 1.1 --build-number 5
```

Это пример номера, а не автоматическое утверждение версии. Для каждого выпуска
используйте новый build number; уже существующая папка релиза не перезаписывается.
Скрипт собирает **нативную архитектуру Mac сборки**, например arm64. Universal и
работа на Intel не заявляются без отдельной сборки и QA. Release отключает
оптимизацию ggml под CPU компьютера сборки и использует отдельный Swift scratch
directory, чтобы не переиспользовать бинарник, слинкованный с прежними библиотеками.
Матрица реальных устройств всё равно обязательна.

Последовательность:

1. Проверить Developer ID и профиль, создать workspace `build/releases/.work-*`.
2. Собрать отдельный `.app`, проставить версию/build в staged Info.plist, включить
   лицензии whisper.cpp и bundled Silero VAD. Рабочий `build/Frazia.app` не менять.
3. Подписать вложенный код изнутри наружу, затем app: secure timestamp, hardened
   runtime, единственное entitlement `com.apple.security.device.audio-input`.
   AX-разрешение пользователь выдаёт через настройки macOS; sandbox не включается.
4. Проверить подпись, entitlement, metadata и архитектуру. Создать ZIP для Apple,
   отправить notarization; принять только статус `Accepted`.
5. Прикрепить ticket к app, проверить `stapler validate` и `spctl`.
6. Создать drag-to-Applications DMG с инструкциями; подписать, отдельно notarize,
   staple и проверить его. Создать ZIP **из app с ticket**.
7. Проверить app из распакованного финального ZIP и из смонтированного read-only
   DMG, размонтировать образ; посчитать SHA-256 и записать manifest.
8. Только после всех проверок перенести файлы в финальную папку
   `build/releases/Frazia-<version>-<build>-<arch>/`.

В финальной папке: `.dmg`, `.zip`, `INSTALL.txt`, `SHA256SUMS` и `release.json`
с коммитом, платформой, номерами и ID заявок Apple. Секреты туда не копируются.
Поле `ready=true` в manifest означает прохождение автоматических проверок
артефактов; чистая установка и продуктовая QA проверяются отдельно перед публикацией.
Скачанные пользовательские ASR-модели, записи, API-ключи и история в app не входят.
Bundled публичная модель Silero VAD входит намеренно и проверяется по SHA-256.

Если Apple ещё обрабатывает заявку, скрипт ждёт не больше 45 секунд за один этап,
возвращает код **2** и сохраняет ID/hash. Продолжить после ожидания:

```sh
python3 Scripts/release.py resume 'build/releases/.work-<имя из вывода>'
```

Существующая заявка используется повторно; одинаковый ZIP/DMG не отправляется
ещё раз. Нужны тот же signing identity и профиль команды Apple. Изменение уже
отправленного файла приводит к отказу. Код **1** означает ошибку; финальная папка
не создаётся. Ошибки stapling могут быть временными из-за доставки ticket:
workspace сохранён, но после изменения файла/неполного завершения проверок
может потребоваться новая чистая попытка с новым build number. При потере ответа
на сам upload сначала проверьте историю Apple, прежде чем повторять отправку.

Локальные build/notarization logs остаются в игнорируемом workspace. Перед
передачей кому-либо просмотрите их и удалите персональные сведения. Workspace
и бинарники не коммитить. Не обходить отказ Gatekeeper через отключение защиты
или снятие quarantine вместо исправления подписи.

## Проверки перед публикацией

Автоматические проверки Apple на Mac сборки не заменяют чистую установку.
До загрузки на сайт выполнить на чистом профиле/другом Mac с заявленной ОС:

- Скачать финальный файл по HTTPS с сохранением quarantine, сверить SHA256SUMS.
- Перетащить app в Applications, проверить запуск, имя/иконку, отказ/выдачу
  Microphone и Accessibility, локальное распознавание после загрузки модели.
- Проверить offline запуск stapled app и сохранность моделей/истории после
  замены предыдущей версии; проверить автозапуск и повторный запрос прав.
- Проверить сбои/отмену и реальные текстовые поля, включая Terminal и Electron.
- Подтвердить privacy/data-retention работу #4 и аппаратную матрицу #18;
  воспроизводимость/CI относится к #6. Открытые зависимости не считать выполненными.

Возврат: завершить app и заменить его предыдущим проверенным пакетом в
`/Applications`, сохранив Bundle ID и не удаляя его заранее в Корзину. Данные
находятся вне app; будущие изменения форматов/миграций пользовательских данных
должны сохранять обратимость для безопасного отката.

## Автообновление через Sparkle 2 (Issue #16)

- **Модель доверия и совместимости:** обновления доставляются в виде ZIP с
  прикреплённым notarization ticket по HTTPS (фид `SUFeedURL` =
  `https://dvoineu.github.io/Frazia/appcast.xml`, архивы на GitHub Releases).
  Sparkle 2 при наличии `SUPublicEDKey` проверяет EdDSA вместо обязательной
  проверки Apple Code Signature (режим `OR`), поэтому перед заменой бандла на
  месте (`replaceItemAtURL`) встроенный шлюз `SignatureVerifyingUserDriver` /
  `BundleCodeSignatureValidator` дополнительно выполняет fail-closed проверку
  распакованного `.app` через `SecStaticCodeCheckValidityWithErrors` по
  Designated Requirement работающего приложения (`identifier "dev.voicehelper.VoiceHelper"`,
  `Developer ID Application`, Team ID `5W9K96U25G`, наличие `Sparkle.framework`),
  чтобы невалидный или ad-hoc пакет не сломал запись `csreq` в TCC. Фид задаёт
  `sparkle:minimumSystemVersion` (`13.0`), `sparkle:hardwareRequirements`
  (`arm64`) и монотонный `CFBundleVersion` для защиты от несовместимой ОС,
  архитектуры и случайного downgrade. Отложенная установка при выходе
  (`willInstallUpdateOnQuit` / `SUAllowsAutomaticUpdates`) отключена.
- **Упаковка без sandbox:** в `Contents/Frameworks/Sparkle.framework` удаляются
  неиспользуемые `XPCServices` (включая symlink на верхнем уровне). Скрипты
  подписывают вложенные `Updater.app`, `Autoupdate` и `Sparkle.framework`
  изнутри наружу с hardened runtime и secure timestamp (без `codesign --deep`).
- **Ключ Ed25519 в Keychain:** закрытый ключ хранится в локальном macOS
  Keychain под аккаунтом `dev.voicehelper.VoiceHelper` (`generate_keys --account
  dev.voicehelper.VoiceHelper`). Не экспортируйте и не коммитьте закрытый ключ.
  Во время `check`/`prepare`/`release`/`resume` `Scripts/release.py` проверяет
  совпадение открытого ключа из Keychain с `SUPublicEDKey`, подписывает итоговый
  `.zip` и записывает `sparkle.ed_signature` и `length` в `release.json`.
- **Генерация `site/appcast.xml`:** после проверки финальной папки релиза:

```sh
python3 Scripts/release.py appcast \
  --release-dir build/releases/Frazia-<version>-<build>-arm64 \
  --notes docs/releases/v<version>-build.<build>.md \
  --channel stable
```

  Для предрелизного канала передайте `--channel beta` (`<sparkle:channel>beta</sparkle:channel>`).
  Команда сохраняет актуальный элемент каждого канала (`stable` / `beta`) и
  архитектуры; для отката фида повторно сгенерируйте `site/appcast.xml` из
  предыдущей проверенной папки релиза и откатите PR.
- **Поведение приложения:** `SUSendProfileInfo = false`, проверка по расписанию
  (`86400` с) отключается в `dev`-сборках и при запуске вне `/Applications`, а
  перезапуск для установки откладывается, пока активна диктовка.

## Локальные проверки разработки

```sh
python3 -m unittest discover -s Tests -p 'packaging_test.py' -v
python3 -m unittest discover -s Tests -p 'release_test.py' -v
zsh -n build.sh && zsh -n Scripts/sign-app.sh
```

Release-тесты используют фикстуры внешних инструментов и не отправляют ничего
Apple. Они проверяют отказ при отсутствии/неверном сертификате, signing error,
нерабочем профиле, rejected notarization, stapling/Gatekeeper failure и
возобновление ожидающей заявки без повторной отправки. Их успех не означает,
что реальный пакет подписан, notarized или прошёл clean-install QA.

Источники: [Developer ID](https://developer.apple.com/developer-id/),
[Notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution),
[Packaging Mac software](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution),
[Audio Input entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.microphone).
