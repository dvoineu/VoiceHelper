import AppKit
import Carbon
import CoreAudio
import XCTest
@testable import Frazia

final class CommandPaletteTests: XCTestCase {
    // MARK: - Command Palette (#220)

    @MainActor
    func testEmptyQueryReturnsCuratedTopItemsAndBilingualPrefixSearchFindsSettingsWithinFourChars() async {
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: {
                AudioInputSnapshot(
                    inputs: [
                        AudioInputDevice(id: 1, uid: "mac-mic", name: "MacBook Pro Microphone", sampleRate: 48000, channels: 1, transport: kAudioDeviceTransportTypeBuiltIn),
                        AudioInputDevice(id: 2, uid: "airpods", name: "AirPods Pro", sampleRate: 24000, channels: 1, transport: kAudioDeviceTransportTypeBluetooth),
                    ],
                    defaultID: 1
                )
            }
        )
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "Переносим созвон на четверг в 15:00" },
            insertText: { _, _, _, _, _ in .inserted },
            audioDevices: devices,
            sessionStore: temporaryStore()
        )
        defer { state.shutdown() }
        await devices.refreshAsync()
        await runDictation(state)

        let updates = UpdateController(state: state, eligibility: .enabled(feedOverride: nil), startSparkle: false)
        updates.handleBackgroundUpdateFound(version: "2.4")
        let hardware = MacHardware(chipName: "Apple M4", isAppleSilicon: true, memoryGB: 24)
        let items = CommandPaletteEngine.buildItems(
            state: state,
            updates: updates,
            hardware: hardware,
            isDownloaded: { _ in true }
        )

        // Empty query shows curated top items (Start, Paste Last, active language/mic, update, recent dictation).
        let emptyResults = CommandPaletteEngine.filter(items: items, query: "")
        XCTAssertTrue(emptyResults.contains { $0.command == .toggleDictation })
        XCTAssertTrue(emptyResults.contains { $0.command == .pasteLast })
        XCTAssertTrue(emptyResults.contains { $0.command == .selectLanguage(code: "auto") })
        XCTAssertTrue(emptyResults.contains { $0.command == .checkForUpdates })
        XCTAssertTrue(emptyResults.contains { if case .pasteDictation = $0.command { return true }; return false })

        // Bilingual <= 4 character queries find every major setting.
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "англ").first?.command, .selectLanguage(code: "en"))
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "eng").first?.command, .selectLanguage(code: "en"))
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "мик air").first?.command, .selectMicrophone(uid: "airpods"))
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "mic air").first?.command, .selectMicrophone(uid: "airpods"))
        XCTAssertTrue(CommandPaletteEngine.filter(items: items, query: "точн").contains { $0.command == .selectPreset(.maximumAccuracy) })
        XCTAssertTrue(CommandPaletteEngine.filter(items: items, query: "быст").contains { $0.command == .selectPreset(.ultraFast) })
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "обнов").first?.command, .checkForUpdates)
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "созвон").first?.group, .dictations)
        XCTAssertEqual(CommandPaletteEngine.filter(items: items, query: "наст").first?.command, .openSettings)

        // Unknown query returns empty result cleanly.
        XCTAssertTrue(CommandPaletteEngine.filter(items: items, query: "zzzzunknown").isEmpty)
    }

    @MainActor
    func testHideDictationTextInPanelExcludesDictationTextFromPaletteSearch() async {
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "Секретный договор номер 42" },
            insertText: { _, _, _, _, _ in .inserted },
            sessionStore: temporaryStore()
        )
        defer { state.shutdown() }
        await runDictation(state)
        state.hideDictationTextInPanel = true

        let updates = UpdateController(state: state, startSparkle: false)
        let items = CommandPaletteEngine.buildItems(state: state, updates: updates, isDownloaded: { _ in true })

        XCTAssertFalse(items.contains { $0.group == .dictations })
        XCTAssertTrue(CommandPaletteEngine.filter(items: items, query: "секретный").isEmpty)
        let pasteItem = items.first { $0.command == .pasteLast }
        XCTAssertFalse(pasteItem?.subtitle.contains("Секретный") ?? true)
    }

    @MainActor
    func testCommandPaletteHotkeyConflictDetection() {
        let manager = HotkeyManager(registerKey: { _, _, _ in noErr }, installHandler: false)
        let duplicate = Hotkey.toggleDefault
        let conflicts = manager.registerConflicts(
            toggle: Hotkey.toggleDefault,
            pushToTalk: nil,
            pasteLast: Hotkey.pasteLastDefault,
            commandPalette: duplicate
        )
        XCTAssertEqual(
            conflicts[.commandPalette],
            ShortcutConflict(action: .commandPalette, kind: .duplicate(otherAction: .toggle), keyDisplay: duplicate.display)
        )

        let unique = Hotkey(keyCode: 35, modifiers: UInt32(optionKey | shiftKey)) // ⌥⇧P
        let clean = manager.registerConflicts(
            toggle: Hotkey.toggleDefault,
            pushToTalk: nil,
            pasteLast: Hotkey.pasteLastDefault,
            commandPalette: unique
        )
        XCTAssertNil(clean[.commandPalette])
    }

    // MARK: - Voice Command Research Corpus (#221)

    @MainActor
    func testVoiceCommandMatcherCorpusAccuracyAmbiguityAndIsolationFromNormalDictation() async {
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: {
                AudioInputSnapshot(
                    inputs: [
                        AudioInputDevice(id: 1, uid: "mac-mic", name: "MacBook Pro Microphone", sampleRate: 48000, channels: 1, transport: kAudioDeviceTransportTypeBuiltIn),
                        AudioInputDevice(id: 2, uid: "airpods", name: "AirPods Pro", sampleRate: 24000, channels: 1, transport: kAudioDeviceTransportTypeBluetooth),
                    ],
                    defaultID: 1
                )
            }
        )
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "язык английский" },
            insertText: { _, _, _, _, _ in .inserted },
            audioDevices: devices,
            sessionStore: temporaryStore()
        )
        defer { state.shutdown() }
        await devices.refreshAsync()
        await runDictation(state)

        let updates = UpdateController(state: state, eligibility: .enabled(feedOverride: nil), startSparkle: false)
        let hardware = MacHardware(chipName: "Apple M4", isAppleSilicon: true, memoryGB: 24)
        let items = CommandPaletteEngine.buildItems(state: state, updates: updates, hardware: hardware, isDownloaded: { _ in true })

        // 16 unambiguous RU + EN voice commands -> must match exact expected command.
        let validCommands: [(String, CommandPaletteItem.Command)] = [
            ("язык английский", .selectLanguage(code: "en")),
            ("переключи на русский", .selectLanguage(code: "ru")),
            ("язык авто", .selectLanguage(code: "auto")),
            ("язык немецкий", .selectLanguage(code: "de")),
            ("включи быстрые ответы", .selectPreset(.ultraFast)),
            ("режим письма и документы", .selectPreset(.highAccuracy)),
            ("качество максимальная точность", .selectPreset(.maximumAccuracy)),
            ("повседневный текст", .selectPreset(.balanced)),
            ("микрофон airpods", .selectMicrophone(uid: "airpods")),
            ("открой настройки", .openSettings),
            ("открой все диктовки", .openDictations),
            ("выйти", .quit),
            ("language english", .selectLanguage(code: "en")),
            ("switch to russian", .selectLanguage(code: "ru")),
            ("mode quick replies", .selectPreset(.ultraFast)),
            ("open settings", .openSettings),
        ]
        for (phrase, expected) in validCommands {
            let outcome = PaletteVoiceCommandMatcher.match(transcript: phrase, items: items)
            if case .matched(let item) = outcome {
                XCTAssertEqual(item.command, expected, "Phrase '\(phrase)' matched wrong command")
            } else {
                XCTFail("Expected .matched(\(expected)) for '\(phrase)', got \(outcome)")
            }
        }

        // 4 ambiguous category-only phrases -> must NEVER auto-execute; must return .ambiguous.
        let ambiguousPhrases = ["язык", "качество", "микрофон", "language"]
        for phrase in ambiguousPhrases {
            let outcome = PaletteVoiceCommandMatcher.match(transcript: phrase, items: items)
            if case .ambiguous(let candidates) = outcome {
                XCTAssertGreaterThan(candidates.count, 1, "Expected multiple candidates for '\(phrase)'")
            } else {
                XCTFail("Expected .ambiguous for '\(phrase)', got \(outcome)")
            }
        }

        // 4 ordinary dictation sentences -> must return .noMatch.
        let ordinarySentences = [
            "Привет, давай перенесём созвон на четверг после обеда",
            "Нужно проверить договор и отправить английский вариант клиенту",
            "Please send me the updated settings document by tomorrow",
            "Я купил новые наушники и микрофон для подкаста",
        ]
        for sentence in ordinarySentences {
            XCTAssertEqual(
                PaletteVoiceCommandMatcher.match(transcript: sentence, items: items),
                .noMatch,
                "Ordinary sentence '\(sentence)' must not match a command"
            )
        }

        // Strict isolation: normal dictation VoiceCommands NEVER interprets settings commands.
        for (phrase, _) in validCommands {
            let applied = VoiceCommands.apply(phrase)
            XCTAssertEqual(applied.text, phrase, "Normal dictation VoiceCommands must not alter '\(phrase)'")
            XCTAssertFalse(applied.submit, "Normal dictation must not trigger send for '\(phrase)'")
        }
    }
}
