# VoiceHelper: Mac App Store и разовая покупка

Дата проверки: **31 октября 2026**. Исследование: [#93](https://github.com/dvoineu/VoiceHelper/issues/93).
База исходников: `main` на `fb49af5e0caf6ba870f819db23899e611b38b92f`.
Это анализ исходников и первичных источников, а не результат App Review или запуска sandbox-сборки.
Владелец подтвердил: действующий аккаунт App Store уже есть и работает, сам владелец находится в Беларуси. Повторная регистрация не нужна; состояние соглашений, банка и Small Business Program в аккаунте не проверялось.

## Решение, которое предлагается владельцу

**Текущую сборку не отправлять. Сначала проверить sandbox-вариант основной функции.**
Разовая продажа разрешена. Главный технический риск — нынешняя вставка через Accessibility API, а не монетизация.
Для полноценной рабочей версии ценовая гипотеза: **$19.99 на запуске, затем $29.99** в базовом US storefront. Это рекомендация для проверки спросом, не установленная оптимальная цена.

Варианты распространения:

| Канал | Что сохраняем / проверяем | Ограничение |
| --- | --- | --- |
| Mac App Store | Локальное распознавание; отдельно доказываем вставку без AX | Нынешние гарантии проверки поля, каретки и успешности вставки перенести нельзя без поддерживаемого решения |
| Напрямую с сайта | Нынешняя AX-интеграция, после production QA | Нужны Developer ID, hardened runtime, notarization, продажи и обновления вне Store |

Для Mac нужен **Mac App Store**. Это исследование не оценивает перенос на iPhone/iPad.

## Что действительно мешает App Review

Apple требует sandbox для MAS (2.4.5). Также требуются самостоятельный bundle, упаковка средствами Xcode и обновления через Store; собственные license keys в MAS запрещены. Для передачи персональных данных сторонним AI требуется явное разрешение заранее (5.1.2(i)); privacy policy должна быть доступна в приложении и metadata (5.1.1). [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/).

Apple DTS прямо подтверждает, что assistive Accessibility API в sandbox не поддерживаются. Пользовательское разрешение в System Settings этого не исправляет. `com.apple.security.accessibility` — несуществующий entitlement. [Ответ DTS](https://developer.apple.com/forums/thread/794253), [разъяснение entitlements](https://developer.apple.com/forums/thread/799000), [App Sandbox](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox).

В нашем [InsertionTarget.swift](../Sources/VoiceHelper/InsertionTarget.swift) используются `AXUIElementCreateSystemWide`, чтение focused field/selection, запись `kAXSelectedTextAttribute`, определение каретки и публикация keyboard/mouse events. Это существенная часть продукта. Там же `SecureInput.ownerPID()` читает `kCGSSessionSecureInputPID` из IORegistry: это отдельно требует устранения зависимости от неподдерживаемого механизма для MAS.

**Это не доказательство, что вся диктовка в MAS невозможна.** В обсуждении sandbox-диктовки автор сообщает об успешном clipboard + `CGEvent.post` в TextEdit. Это опыт стороннего разработчика, а не одобрение Apple. DTS подтверждает отсутствие поддерживаемого способа узнать, есть ли focused editable field, или проверить принятие вставки; системный Secure Input можно определить, его владельца поддерживаемым способом — нет. [Обсуждение и ответ Apple](https://developer.apple.com/forums/thread/848711).

Нужно проверить упрощённую вставку в текущий фокус без AX, сохранение текста для ручного восстановления и допустимые разрешения. AppKit Services также можно исследовать, но они не доказаны как замена текущему взаимодействию. Технический успех прототипа и консультация Apple не гарантируют review.

## Сопоставление с репозиторием

| Область | Найдено | Что сделать перед отправкой |
| --- | --- | --- |
| Sandbox | В tracked-файлах нет `.entitlements`; локальный `codesign -d --entitlements` не вывел entitlements | Отдельная MAS-конфигурация с проверенными capabilities; локальный build не считать sandbox-тестом |
| Подпись | [sign-app.sh](../Scripts/sign-app.sh) ищет Apple Development, иначе ad-hoc; нет store packaging/upload pipeline | Store signing/provisioning и валидация Apple. SwiftPM не запрещён и сам по себе не требует переписывания проекта |
| Микрофон | [Info.plist](../Resources/Info.plist) уже содержит `NSMicrophoneUsageDescription` | Включить Audio Input capability средствами Xcode; проверить разрешение и отказ в sandbox |
| Клавиши и вставка | [HotkeyManager.swift](../Sources/VoiceHelper/HotkeyManager.swift), `InsertionTarget`, `SubmitKey` | Проверить tap/hold, смену приложений, secure input, denied permissions; не объявлять весь CGEvent запрещённым |
| Модели | [ModelStore.swift](../Sources/VoiceHelper/ModelStore.swift): Hugging Face, закреплены размеры/SHA-256 | Проверить контейнер, миграцию, размер загрузки, лицензии и доступность моделей reviewer |
| Cloud | OpenAI/Groq/custom HTTP и Deepgram WebSocket, ключи в Keychain | Явное согласие до отправки голоса; адресат, стоимость и политика провайдера раскрыты заранее |
| Privacy | Есть пояснения передачи аудио в Settings и подтверждение повторной cloud-отправки в History | Не найден полноценный policy URL/первичное явное cloud-consent. Пассивную подпись не считать доказательством соответствия |
| History | [SessionStore.swift](../Sources/VoiceHelper/SessionStore.swift): ограничение хранения, AES-GCM, ключ в Keychain | Проверить удаление/TTL/перезапуск/миграцию и отсутствие чувствительных данных в диагностике |
| Поддерживаемые Mac | Deployment target macOS 13; `build.sh` собирает архитектуру текущего Mac; существующий локальный бинарник arm64 | Заявлять только проверенные ОС/чипы; Universal не обязателен для Apple Silicon-only версии |
| Готовность продукта | Открыты стабильность [#43](https://github.com/dvoineu/VoiceHelper/issues/43), QA [#18](https://github.com/dvoineu/VoiceHelper/issues/18), onboarding [#17](https://github.com/dvoineu/VoiceHelper/issues/17) | Подтвердить актуальность дефектов и устранить блокирующие; открытый Issue сам по себе не доказывает воспроизведение бага |

Capabilities и упаковку настраивать по [App Sandbox в Xcode](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox) и [Packaging Mac software](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution). Для cloud и загрузок нужен разрешённый исходящий сетевой доступ. Не придумывать entitlement по аналогии.

Загрузка ML weights не равна автоматически загрузке исполняемого кода. Apple документирует скачивание Core ML моделей, однако это не blanket-разрешение для ggml. Пояснить reviewer, что inference-код включён в bundle, модели — данные для уже заявленной функции; проверить коммерческие лицензии Whisper weights, whisper.cpp, Silero и транзитивных компонентов. [Apple: загрузка моделей](https://developer.apple.com/documentation/coreml/reducing-the-size-of-your-core-ml-app).

Для App Privacy данные, оставшиеся на устройстве, не считаются collected. Для cloud нельзя автоматически ставить Data Not Collected: нужны фактические условия обработки/хранения провайдера. Проверить Audio Data, Other User Content и диагностику; отсутствие собственного backend не освобождает от оценки. [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/).

`PrivacyInfo.xcprivacy` проверить по используемым SDK и данным. Не считать отсутствие required-reason декларации UserDefaults автоматическим отказом macOS: у соответствующей части документации отдельный список платформ без macOS. [Privacy manifest files](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files).

## Как продавать разово

| Модель | Покупатель | Реализация | Оценка |
| --- | --- | --- | --- |
| Платная загрузка | Платит один раз до установки | Ненулевая цена приложения в Connect; отдельный IAP для этой оплаты не нужен | Самый простой первый выпуск, но нельзя попробовать на своём Mac до покупки |
| Бесплатная загрузка + non-consumable IAP | Сначала проверяет работу, затем разблокирует один раз | StoreKit, проверка entitlement, восстановление покупки и сценарии возврата | Лучше подходит к зависимости качества от Mac/микрофона; больше разработки |

Обе модели без подписки. Non-consumable покупается один раз и не истекает от использования. [Apple: Set a price](https://developer.apple.com/help/app-store-connect/manage-app-pricing/set-a-price/), [типы IAP](https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-types).

Если приоритет — минимум изменений после sandbox-проверки, выбрать платную загрузку. Если нужна проба прямо в Store, выбрать бесплатный проверочный сценарий и одну бессрочную покупку. Это продуктовая рекомендация, не требование Apple. Не делать подписку ради trial.

В цену включать локальное распознавание. Cloud — только по собственным ключам пользователя с отдельными расходами у провайдера либо по отдельно рассчитанной модели. Не обещать безлимитный платный cloud навсегда за $19.99.

При подготовке текста покупки применять `interface-naming`: вместо неоднозначного обещания «всё навсегда» точно назвать разовую оплату приложения, доступные функции и отдельные расходы cloud. Утверждение о приватности привязывать к локальному режиму; переключение на облако должно объяснять передачу аудио.

Действующему Account Holder нужно проверить актуальные Paid Apps Agreement, tax/banking. Для стандартных условий опубликована комиссия 30%; Small Business Program даёт 15% после вступления при соблюдении правил, включая связанные аккаунты и порог proceeds $1 млн. Понижение не автоматическое. Developer Program стоит $99/год или местный эквивалент — это расход разработчика. [Выплаты](https://developer.apple.com/help/app-store-connect/getting-paid/overview-of-receiving-payments/), [Membership](https://developer.apple.com/programs/whats-included/), [Small Business](https://developer.apple.com/app-store/small-business-program/).

Юрисдикцию аккаунта/банка нельзя вывести из местонахождения владельца. Доступ к его Connect не проверялся; повторную регистрацию и смену страны отчёт не предлагает.

## Цена и конкуренты

Снимок публичных цен на дату исследования; storefront, налоги, скидки и охват лицензии различаются. Это ориентиры, а не сопоставимые по всем функциям продукты.

| Продукт | Публичная цена | Почему релевантен |
| --- | --- | --- |
| [VoiceInk](https://tryvoiceink.com/) | $25 на 1 Mac; $39 на 2; $49 на 3, разово | Прямой конкурент локальной диктовки; не ориентироваться исключительно на дорогие cloud-продукты |
| [dictop в US App Store](https://apps.apple.com/us/app/dictop-ai-voice-dictation/id6480409728?platform=mac) | В списке IAP Lifetime access $6.99; cloud отдельно | Есть дешёвый MAS-конкурент, заявляющий автоматическую вставку. Listing не раскрывает его архитектуру и точные entitlement/условия покупки для каждой платформы |
| [Superwhisper](https://superwhisper.com/docs/billing/plans) | Локальная Whisper-диктовка бесплатно; Pro lifetime $249.99 | Бесплатный baseline очень силён; платный Pro включает существенно больше функций |
| [MacWhisper](https://goodsnooze.gumroad.com/l/macwhisper) | На проверенной странице Pro $75.40; разово | Более широкий инструмент транскрипции; валюта/checkout могут отличаться |

**Рекомендация:** $19.99 как стартовая цена полноценной стабильной версии; $29.99 как следующая проверяемая цена после отзывов и подтверждения надёжности. С текущими неизвестными не начинать с $49–99: нет данных о готовности платить и доказанного преимущества над бесплатными/дешёвыми альтернативами. Если MAS-версия позволяет только ручное Copy/Paste, пересмотреть продукт и цену отдельно; не оценивать её как полную версию.

При одной лишь комиссии (без налогов, возвратов, FX, поддержки и прочих расходов):

| Цена | Остаток при 15% | Остаток при 30% |
| --- | --- | --- |
| $19.99 | $16.99 | $13.99 |
| $29.99 | $25.49 | $20.99 |

Это не прогноз банковской выплаты. Региональные цены задаются через Connect, а не простым переводом USD в рубли.

Проверять последовательно $19.99 и $29.99 на сопоставимых источниках трафика: покупки на просмотр карточки, proceeds на посетителя, возвраты и обращения по вставке/первому запуску. При одинаковой комиссии $29.99 выигрывает по gross revenue на посетителя, если конверсия остаётся выше примерно 2/3 от конверсии $19.99; расходы и возвраты могут изменить вывод. Малое число покупок не считать доказательством оптимума. До запуска проверить с внешними тестировщиками, готовы ли они платить после использования на собственном Mac.

## Порядок подготовки

1. **Разрешить техническую развилку:** [#94](https://github.com/dvoineu/VoiceHelper/issues/94), sandbox-прототип без AX. Зафиксировать допустимую вставку и ограничения; при необходимости запросить разъяснение у Apple. Если основной сценарий не сохраняется — прямой канал [#15](https://github.com/dvoineu/VoiceHelper/issues/15).
2. **Privacy и надёжность:** существующие [#4](https://github.com/dvoineu/VoiceHelper/issues/4), #17, #18, #43. Чистая установка, отказ permissions, offline после загрузки модели, download failure, запись/отмена, Terminal/Chromium/Electron, secure input, удаление данных и перезапуск. Это план проверок, здесь они не выполнены.
3. **Store pipeline и покупка:** [#95](https://github.com/dvoineu/VoiceHelper/issues/95). Подписать и валидировать отдельный магазинный артефакт; проверить контейнер/миграции, модели/лицензии, выбранную оплату и восстановление IAP, если он выбран.
4. **App Store Connect:** создать macOS app record и Bundle ID/profiles, metadata, screenshots реальных функций, support/privacy URLs, возрастной рейтинг, App Privacy, категорию, цену/территории. Заполнить export compliance с учётом HTTPS и CryptoKit/AES-GCM — не проставлять освобождение без оценки. Для продаж в ЕС проверить trader-информацию DSA. [Export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/), [DSA](https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements/).
5. **Review notes:** объяснить menu bar запуск, разрешения, загрузку моделей и полный локальный сценарий без платного стороннего аккаунта; дать способ проверить каждую заявленную cloud-функцию. Указать ограничения системной вставки и требования к железу. Клиенту не должны требоваться Xcode/cmake, используемые при разработке.

Отдельная notarization не нужна для MAS: проверки входят в подачу; для прямого канала notarization нужна. [Apple: Notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

Не переносить требования iOS на Mac: объявление об обязательном SDK 26 с 28.04.2026 перечисляет другие платформы, но не macOS. Перед подачей сверить актуальный upload toolchain, использовать поддерживаемый стабильный Xcode. Deployment target macOS 13 и SDK сборки — разные параметры. [Объявление Apple](https://developer.apple.com/news/?id=ueeok6yw), [Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/).

## Что проверено и что остаётся неизвестным

Проверены исходники, tracked build/signing-файлы, наличие entitlements у существующего локального bundle, публичные Apple-правила и цены конкурентов. Существующий bundle мог быть собран с другой ревизии и не служит доказательством поведения текущего `main`.
Sandbox-прототип, новое выполнение сборки/тестов, clean-install QA, коммерческий license audit, Connect validation и App Review не выполнялись. Документ меняет только результаты исследования; код приложения и настройки продаж не менялись. App Review одобряет конкретный поданный билд; численную вероятность одобрения без такого испытания оценивать необоснованно.
