# VoiceHelper: Mac App Store и бесплатная локальная диктовка

Дата проверки: **31 октября 2026**. Исследование: [#93](https://github.com/dvoineu/VoiceHelper/issues/93).
База исходников: `main` на `fb49af5e0caf6ba870f819db23899e611b38b92f`.
**Исторический снимок:** выводы о коде, статусе задач, правилах и ценах относятся
к указанной дате и ревизии. После исследования приложение переименовано в Frazia,
прямой выпуск опубликован, а отдельный sandbox-прототип описан в #94 и PR #97.
Перед решениями о выпуске нужно заново проверить действующие правила и код;
исторические ссылки на исходники закреплены за исследованной ревизией.
Это анализ исходников и первичных источников, а не результат App Review или запуска sandbox-сборки.
Владелец подтвердил: действующий аккаунт App Store уже есть и работает, сам владелец находится в Беларуси. Повторная регистрация не нужна; состояние соглашений, банка и Small Business Program в аккаунте не проверялось.

## Актуальное направление после обсуждения

**Текущую сборку не отправлять. Сначала проверить sandbox-вариант основной функции.**
Главный технический риск — нынешняя вставка через Accessibility API. Бесплатность приложения не меняет sandbox-требования.
После первоначального исследования владелец предложил **бесплатную локальную диктовку с фокусом на языковых аудиториях вне Apple Intelligence**. Это актуальное направление; первоначальная гипотеза $19.99/$29.99 ниже сохранена только как история рассмотренной монетизации, а не план запуска.

Варианты распространения:

| Канал | Что сохраняем / проверяем | Ограничение |
| --- | --- | --- |
| Mac App Store | Локальное распознавание; отдельно доказываем вставку без AX | Нынешние гарантии проверки поля, каретки и успешности вставки перенести нельзя без поддерживаемого решения |
| Напрямую с сайта | Нынешняя AX-интеграция, после production QA | Нужны Developer ID, hardened runtime, notarization, доставка и обновления вне Store |

Для Mac нужен **Mac App Store**. Это исследование не оценивает перенос на iPhone/iPad.

## Языковая аудитория и позиционирование

Нужно различать три вещи: распознавание речи Whisper, обычную Dictation macOS и функции Apple Intelligence, включая редактирование текста. Доступность различается по конкретной функции. На дату проверки русский, украинский и польский отсутствуют в опубликованном списке языков Apple Intelligence; обычная Dictation macOS эти языки поддерживает, а русский также присутствует в списке on-device dictation. Поэтому отсутствие Apple Intelligence само по себе не доказывает неудовлетворённый спрос на диктовку. [Языки Apple Intelligence](https://support.apple.com/ru-ru/121115), [доступность функций macOS](https://www.apple.com/macos/feature-availability/).

В текущем [AppState.swift](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Sources/VoiceHelper/AppState.swift) русский, украинский, польский и арабский уже можно выбрать для распознавания. Предлагаемый первый фокус — русскоязычные пользователи, затем проверка украинского и польского с носителями языка. Это гипотеза удобства запуска и сбора обратной связи, не измеренная оценка размера рынка. Другие языки сохранять доступными; языковую аудиторию определять через описание и тестирование, а не через блокировку языков или стран.

Белорусский есть в языковом словаре Whisper, но его нет в обычном списке Dictation Apple и явном выборе языков VoiceHelper. Это кандидат на отдельную проверку качества, не обещание готовой поддержки. Наличие кода языка не гарантирует полезную точность выбранной модели. [Whisper tokenizer](https://github.com/openai/whisper/blob/main/whisper/tokenizer.py), [Apple Dictation](https://www.apple.com/macos/feature-availability/).

Предлагаемая основная формулировка: **«Бесплатная локальная диктовка для Mac. Говорите на своём языке — получайте текст без Apple Intelligence.»** После языковых проверок уточнить доказанный список языков и требования к Mac. «Локальная» относится к выбранному локальному режиму; для работы без интернета сначала требуется скачать модель. Не заявлять замену всей Apple Intelligence: текущая транскрипция не равна AI-переписыванию, пониманию контекста или работе Siri.

Граница бесплатного предложения: локальное распознавание без покупки, подписки, обязательного API-ключа и искусственного лимита слов. Технические ограничения записи/памяти сохраняются и раскрываются отдельно. Cloud остаётся необязательным и может требовать оплаты провайдеру. Платные функции или разовая покупка в будущем требуют отдельного решения; бесплатную загрузку с обязательной платной разблокировкой сейчас не предлагать.

Проверка ценности перед продвижением: одинаковый RU/UK/PL корпус для VoiceHelper и встроенной Dictation на одном Mac; ошибки, пунктуация, задержка и успешность вставки. Начать с коротких сообщений, длинной речи, имён и терминов; не обещать лучшую точность до измерения. Если потребуется рекламировать смешанную речь или белорусский, проверить их отдельно с носителями. Цель первого выпуска — успешная первая диктовка и повторное использование, а не выручка с покупки.

## Что действительно мешает App Review

Apple требует sandbox для MAS (2.4.5). Также требуются самостоятельный bundle, упаковка средствами Xcode и обновления через Store; собственные license keys в MAS запрещены. Для передачи персональных данных сторонним AI требуется явное разрешение заранее (5.1.2(i)); privacy policy должна быть доступна в приложении и metadata (5.1.1). [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/).

Apple DTS прямо подтверждает, что assistive Accessibility API в sandbox не поддерживаются. Пользовательское разрешение в System Settings этого не исправляет. `com.apple.security.accessibility` — несуществующий entitlement. [Ответ DTS](https://developer.apple.com/forums/thread/794253), [разъяснение entitlements](https://developer.apple.com/forums/thread/799000), [App Sandbox](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox).

В нашем [InsertionTarget.swift](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Sources/VoiceHelper/InsertionTarget.swift) используются `AXUIElementCreateSystemWide`, чтение focused field/selection, запись `kAXSelectedTextAttribute`, определение каретки и публикация keyboard/mouse events. Это существенная часть продукта. Там же `SecureInput.ownerPID()` читает `kCGSSessionSecureInputPID` из IORegistry: это отдельно требует устранения зависимости от неподдерживаемого механизма для MAS.

**Это не доказательство, что вся диктовка в MAS невозможна.** В обсуждении sandbox-диктовки автор сообщает об успешном clipboard + `CGEvent.post` в TextEdit. Это опыт стороннего разработчика, а не одобрение Apple. DTS подтверждает отсутствие поддерживаемого способа узнать, есть ли focused editable field, или проверить принятие вставки; системный Secure Input можно определить, его владельца поддерживаемым способом — нет. [Обсуждение и ответ Apple](https://developer.apple.com/forums/thread/848711).

Нужно проверить упрощённую вставку в текущий фокус без AX, сохранение текста для ручного восстановления и допустимые разрешения. AppKit Services также можно исследовать, но они не доказаны как замена текущему взаимодействию. Технический успех прототипа и консультация Apple не гарантируют review.

## Сопоставление с репозиторием

| Область | Найдено | Что сделать перед отправкой |
| --- | --- | --- |
| Sandbox | В tracked-файлах нет `.entitlements`; локальный `codesign -d --entitlements` не вывел entitlements | Отдельная MAS-конфигурация с проверенными capabilities; локальный build не считать sandbox-тестом |
| Подпись | [sign-app.sh](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Scripts/sign-app.sh) ищет Apple Development, иначе ad-hoc; нет store packaging/upload pipeline | Store signing/provisioning и валидация Apple. SwiftPM не запрещён и сам по себе не требует переписывания проекта |
| Микрофон | [Info.plist](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Resources/Info.plist) уже содержит `NSMicrophoneUsageDescription` | Включить Audio Input capability средствами Xcode; проверить разрешение и отказ в sandbox |
| Клавиши и вставка | [HotkeyManager.swift](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Sources/VoiceHelper/HotkeyManager.swift), `InsertionTarget`, `SubmitKey` | Проверить tap/hold, смену приложений, secure input, denied permissions; не объявлять весь CGEvent запрещённым |
| Модели | [ModelStore.swift](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Sources/VoiceHelper/ModelStore.swift): Hugging Face, закреплены размеры/SHA-256 | Проверить контейнер, миграцию, размер загрузки, лицензии и доступность моделей reviewer |
| Cloud | OpenAI/Groq/custom HTTP и Deepgram WebSocket, ключи в Keychain | Явное согласие до отправки голоса; адресат, стоимость и политика провайдера раскрыты заранее |
| Privacy | Есть пояснения передачи аудио в Settings и подтверждение повторной cloud-отправки в History | Не найден полноценный policy URL/первичное явное cloud-consent. Пассивную подпись не считать доказательством соответствия |
| History | [SessionStore.swift](https://github.com/dvoineu/VoiceHelper/blob/fb49af5e0caf6ba870f819db23899e611b38b92f/Sources/VoiceHelper/SessionStore.swift): ограничение хранения, AES-GCM, ключ в Keychain | Проверить удаление/TTL/перезапуск/миграцию и отсутствие чувствительных данных в диагностике |
| Поддерживаемые Mac | Deployment target macOS 13; `build.sh` собирает архитектуру текущего Mac; существующий локальный бинарник arm64 | Заявлять только проверенные ОС/чипы; Universal не обязателен для Apple Silicon-only версии |
| Готовность продукта | Открыты стабильность [#43](https://github.com/dvoineu/VoiceHelper/issues/43), QA [#18](https://github.com/dvoineu/VoiceHelper/issues/18), onboarding [#17](https://github.com/dvoineu/VoiceHelper/issues/17) | Подтвердить актуальность дефектов и устранить блокирующие; открытый Issue сам по себе не доказывает воспроизведение бага |

Capabilities и упаковку настраивать по [App Sandbox в Xcode](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox) и [Packaging Mac software](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution). Для cloud и загрузок нужен разрешённый исходящий сетевой доступ. Не придумывать entitlement по аналогии.

Загрузка ML weights не равна автоматически загрузке исполняемого кода. Apple документирует скачивание Core ML моделей, однако это не blanket-разрешение для ggml. Пояснить reviewer, что inference-код включён в bundle, модели — данные для уже заявленной функции; проверить коммерческие лицензии Whisper weights, whisper.cpp, Silero и транзитивных компонентов. [Apple: загрузка моделей](https://developer.apple.com/documentation/coreml/reducing-the-size-of-your-core-ml-app).

Для App Privacy данные, оставшиеся на устройстве, не считаются collected. Для cloud нельзя автоматически ставить Data Not Collected: нужны фактические условия обработки/хранения провайдера. Проверить Audio Data, Other User Content и диагностику; отсутствие собственного backend не освобождает от оценки. [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/).

`PrivacyInfo.xcprivacy` проверить по используемым SDK и данным. Не считать отсутствие required-reason декларации UserDefaults автоматическим отказом macOS: у соответствующей части документации отдельный список платформ без macOS. [Privacy manifest files](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files).

## Ранее рассмотренная разовая продажа — не план бесплатного запуска

Этот раздел оставлен как справка по исходному запросу. Для актуального бесплатного выпуска не добавлять оплату или StoreKit-разблокировку из этих вариантов.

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

## Историческая ценовая гипотеза и конкуренты

Снимок публичных цен на дату исследования; storefront, налоги, скидки и охват лицензии различаются. Это ориентиры, а не сопоставимые по всем функциям продукты.

| Продукт | Публичная цена | Почему релевантен |
| --- | --- | --- |
| [VoiceInk](https://tryvoiceink.com/) | $25 на 1 Mac; $39 на 2; $49 на 3, разово | Прямой конкурент локальной диктовки; не ориентироваться исключительно на дорогие cloud-продукты |
| [dictop в US App Store](https://apps.apple.com/us/app/dictop-ai-voice-dictation/id6480409728?platform=mac) | В списке IAP Lifetime access $6.99; cloud отдельно | Есть дешёвый MAS-конкурент, заявляющий автоматическую вставку. Listing не раскрывает его архитектуру и точные entitlement/условия покупки для каждой платформы |
| [Superwhisper](https://superwhisper.com/docs/billing/plans) | Локальная Whisper-диктовка бесплатно; Pro lifetime $249.99 | Бесплатный baseline очень силён; платный Pro включает существенно больше функций |
| [MacWhisper](https://goodsnooze.gumroad.com/l/macwhisper) | На проверенной странице Pro $75.40; разово | Более широкий инструмент транскрипции; валюта/checkout могут отличаться |

**Первоначальная гипотеза, заменённая бесплатным направлением:** $19.99 на старте и $29.99 после проверки спроса. Если владелец позднее вернётся к платной модели, пересмотреть цены и конкурентов заново; это не утверждённые цены. Бесплатный Superwhisper также означает, что одной бесплатности недостаточно для отличия продукта: важны проверенные языки, удобство и надёжность.

При одной лишь комиссии (без налогов, возвратов, FX, поддержки и прочих расходов):

| Цена | Остаток при 15% | Остаток при 30% |
| --- | --- | --- |
| $19.99 | $16.99 | $13.99 |
| $29.99 | $25.49 | $20.99 |

Это не прогноз банковской выплаты. Региональные цены задаются через Connect, а не простым переводом USD в рубли.

Если позднее будет отдельно выбран платный продукт, оценивать конверсию и расходы на сопоставимом трафике; это не текущий эксперимент бесплатного выпуска. При одной комиссии $29.99 выигрывает по gross revenue на посетителя, если конверсия выше примерно 2/3 от конверсии $19.99, но расходы и возвраты могут изменить вывод.

## Порядок подготовки

1. **Разрешить техническую развилку:** [#94](https://github.com/dvoineu/VoiceHelper/issues/94), sandbox-прототип без AX. Зафиксировать допустимую вставку и ограничения; при необходимости запросить разъяснение у Apple. Если основной сценарий не сохраняется — прямой канал [#15](https://github.com/dvoineu/VoiceHelper/issues/15).
2. **Privacy и надёжность:** существующие [#4](https://github.com/dvoineu/VoiceHelper/issues/4), #17, #18, #43. Чистая установка, отказ permissions, offline после загрузки модели, download failure, запись/отмена, Terminal/Chromium/Electron, secure input, удаление данных и перезапуск. Это план проверок, здесь они не выполнены.
3. **Store pipeline бесплатного выпуска:** [#95](https://github.com/dvoineu/VoiceHelper/issues/95). Подписать и валидировать отдельный магазинный артефакт; проверить контейнер/миграции, модели/лицензии и доступность локальной диктовки без покупки. Не добавлять IAP для запуска без отдельного решения.
4. **App Store Connect:** создать macOS app record и Bundle ID/profiles, metadata, screenshots реальных функций, support/privacy URLs, возрастной рейтинг, App Privacy, категорию, цену/территории. Заполнить export compliance с учётом HTTPS и CryptoKit/AES-GCM — не проставлять освобождение без оценки. Для продаж в ЕС проверить trader-информацию DSA. [Export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/), [DSA](https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements/).
5. **Review notes:** объяснить menu bar запуск, разрешения, загрузку моделей и полный локальный сценарий без платного стороннего аккаунта; дать способ проверить каждую заявленную cloud-функцию. Указать ограничения системной вставки и требования к железу. Клиенту не должны требоваться Xcode/cmake, используемые при разработке.

Отдельная notarization не нужна для MAS: проверки входят в подачу; для прямого канала notarization нужна. [Apple: Notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

Не переносить требования iOS на Mac: объявление об обязательном SDK 26 с 28.04.2026 перечисляет другие платформы, но не macOS. Перед подачей сверить актуальный upload toolchain, использовать поддерживаемый стабильный Xcode. Deployment target macOS 13 и SDK сборки — разные параметры. [Объявление Apple](https://developer.apple.com/news/?id=ueeok6yw), [Upload builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/).

## Что проверено и что остаётся неизвестным

Проверены исходники, tracked build/signing-файлы, наличие entitlements у существующего локального bundle, публичные Apple-правила и цены конкурентов. Существующий bundle мог быть собран с другой ревизии и не служит доказательством поведения текущего `main`.
Sandbox-прототип, новое выполнение сборки/тестов, clean-install QA, коммерческий license audit, Connect validation и App Review не выполнялись. Документ меняет только результаты исследования; код приложения и настройки продаж не менялись. App Review одобряет конкретный поданный билд; численную вероятность одобрения без такого испытания оценивать необоснованно.
