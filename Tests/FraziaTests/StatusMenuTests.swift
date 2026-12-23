import XCTest
import AppKit
import Carbon
@testable import Frazia

final class StatusMenuTests: XCTestCase {
    func testShortcutsBecomeDisplayOnlyKeyEquivalents() {
        let toggle = Hotkey.toggleDefault.menuKeyEquivalent
        XCTAssertEqual(toggle?.key, " "); XCTAssertEqual(toggle?.modifiers, [.option])
        let paste = Hotkey.pasteLastDefault.menuKeyEquivalent
        XCTAssertEqual(paste?.key, "v"); XCTAssertEqual(paste?.modifiers, [.option, .shift])
        let f5 = Hotkey(keyCode: 96, modifiers: 0).menuKeyEquivalent
        XCTAssertEqual(f5?.key.unicodeScalars.first.map { Int($0.value) }, NSF5FunctionKey)
        XCTAssertNil(Hotkey(keyCode: 200, modifiers: UInt32(cmdKey)).menuKeyEquivalent)
    }

    @MainActor
    func testMenuForEachStateAndLatestDictation() async {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Итоги: релиз переносим на вторник" }, insertText: { _, _, _, _, _ in .attemptedUnverified },
            sessionStore: temporaryStore())
        let delegate = AppDelegate(state: state)
        let menu = NSMenu()
        delegate.menuWillOpen(menu)
        // Without dictations, show a helpful shortcut hint instead of greyed-out Paste/Copy items.
        XCTAssertNil(menu.items.first(where: { $0.title == "Paste Last Dictation" }))
        XCTAssertNil(menu.items.first(where: { $0.title == "Copy Last Dictation" }))
        XCTAssertNotNil(menu.items.first(where: { $0.title.contains("⌥Space") && !$0.isEnabled }))
        XCTAssertNil(menu.items.first(where: { $0.title.hasPrefix("Last ·") }))
        XCTAssertNotNil(menu.items.first(where: { $0.title.hasPrefix("Microphone: ") && $0.submenu != nil }))
        let modeItem = menu.items.first(where: { $0.title.hasPrefix("Mode: ") && $0.submenu != nil })
        XCTAssertNotNil(modeItem)
        XCTAssertFalse(modeItem?.title.contains("Whisper") ?? true)
        // Language is promoted to the first level and no longer nested inside the Mode submenu.
        let langItem = menu.items.first(where: { $0.title.hasPrefix("Language: ") && $0.submenu != nil })
        XCTAssertNotNil(langItem)
        XCTAssertNil(modeItem?.submenu?.items.first(where: { $0.title == "Language" }))
        // Bottom section uses canonical names and moves maintenance actions into More.
        XCTAssertNotNil(menu.items.first(where: { $0.title == "All Dictations…" }))
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Settings…" }))
        XCTAssertNil(menu.items.first(where: { $0.title == "Set Up Frazia…" }))
        let moreSubmenu = menu.items.first(where: { $0.title == "More" })?.submenu
        XCTAssertNotNil(moreSubmenu?.items.first(where: { $0.title == "Repeat Initial Setup…" }))

        // When no shortcut is configured, empty hint directs to Settings.
        state.toggleHotkey = nil
        delegate.menuWillOpen(menu)
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Set a dictation shortcut in Settings" && !$0.isEnabled }))
        state.toggleHotkey = .toggleDefault

        await runDictation(state)
        delegate.menuWillOpen(menu)
        XCTAssertNotNil(menu.items.first(where: { $0.title.hasPrefix("Last ·") && !$0.isEnabled }))
        let paste = menu.items.first(where: { $0.title == "Paste Last Dictation" })
        XCTAssertEqual(paste?.isEnabled, true); XCTAssertEqual(paste?.keyEquivalent, "v")
        XCTAssertEqual(menu.items.first(where: { $0.title == "Copy Last Dictation" })?.isEnabled, true)

        state.phase = .recording
        delegate.menuWillOpen(menu)
        XCTAssertEqual(menu.items.first?.title, "Stop Dictation")
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Cancel Dictation" && $0.isEnabled }))
        XCTAssertEqual(menu.items.first(where: { $0.title == "Paste Last Dictation" })?.isEnabled, false)
        state.phase = .idle; state.shutdown()
    }

    func testRecognitionMenuTitlesAreConciseAndExcludeModelNames() {
        for preset in LocalRecognitionPreset.allCases {
            let title = AppDelegate.recognitionMenuTitle(provider: .local, activePreset: preset)
            XCTAssertTrue(title.hasPrefix("Mode: "), title)
            XCTAssertTrue(title.contains(preset.title), title)
            XCTAssertFalse(title.contains("Whisper"), title)
            XCTAssertLessThanOrEqual(title.count, 40, title)
        }
        XCTAssertEqual(AppDelegate.recognitionMenuTitle(provider: .local, activePreset: nil), "Mode: Custom")
        XCTAssertEqual(AppDelegate.recognitionMenuTitle(provider: .openai, activePreset: nil), "Recognition: OpenAI API")
        XCTAssertEqual(AppDelegate.recognitionMenuTitle(provider: .deepgram, activePreset: nil), "Recognition: Deepgram")
    }

    @MainActor
    func testAvailableUpdateMovesToTopLevelAndIsNotDuplicatedInMore() {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false, sessionStore: temporaryStore())
        defer { state.shutdown() }
        let updates = UpdateController(state: state, eligibility: .enabled(feedOverride: nil), startSparkle: false)
        let delegate = AppDelegate(state: state, updates: updates)
        let menu = NSMenu()

        updates.clearAvailableUpdate()
        delegate.menuWillOpen(menu)
        XCTAssertNil(menu.items.first(where: { $0.title.hasPrefix("Install Update") }))
        XCTAssertNil(menu.items.first(where: { $0.title == "Check for Updates…" }))
        let moreWithoutUpdate = menu.items.first(where: { $0.title == "More" })?.submenu
        XCTAssertNotNil(moreWithoutUpdate?.items.first(where: { $0.title == "Check for Updates…" }))
        XCTAssertNotNil(moreWithoutUpdate?.items.first(where: { $0.title == "Repeat Initial Setup…" }))

        updates.handleBackgroundUpdateFound(version: "2.4.0")
        delegate.menuWillOpen(menu)
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Install Update 2.4.0…" }))
        let moreWithUpdate = menu.items.first(where: { $0.title == "More" })?.submenu
        XCTAssertNil(moreWithUpdate?.items.first(where: { $0.title == "Check for Updates…" }))
        XCTAssertNil(moreWithUpdate?.items.first(where: { $0.title.hasPrefix("Install Update") }))
    }

    @MainActor
    func testRecentLanguagesTracksSelectionOrderWithoutAuto() {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false, sessionStore: temporaryStore())
        defer { state.shutdown() }
        state.languageCode = "ja"
        XCTAssertEqual(state.recentLanguageCodes.first, "ja")
        state.languageCode = "auto"
        XCTAssertEqual(state.recentLanguageCodes.first, "ja")
        XCTAssertFalse(state.recentLanguageCodes.contains("auto"))
        state.languageCode = "en"
        XCTAssertEqual(state.recentLanguageCodes.prefix(2), ["en", "ja"])
    }

    @MainActor
    func testPreviewIsAtMostTwoLines() {
        let text = String(repeating: "слово ", count: 40)
        let preview = AppDelegate.preview(text)
        XCTAssertEqual(preview.split(separator: "\n").count, 2)
        XCTAssertTrue(preview.hasSuffix("…”"))

        let wrapped = AppDelegate.preview("первое второе третье четвёртое пятое шестое седьмое восьмое девятое десятое")
        let inner = wrapped.trimmingCharacters(in: CharacterSet(charactersIn: "“”"))
        for line in inner.split(separator: "\n") {
            let clean = line.hasSuffix("…") ? line.dropLast() : line[...]
            for word in clean.split(separator: " ") {
                XCTAssertTrue(["первое", "второе", "третье", "четвёртое", "пятое", "шестое", "седьмое", "восьмое", "девятое", "десятое"].contains(String(word)), "word was split: \(word)")
            }
        }
    }

    @MainActor
    func testSetupProblemIsFirstMenuItemAndUpdatesStatusAppearance() {
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "" },
            insertText: { _, _, _, _, _ in .inserted },
            sessionStore: temporaryStore()
        )
        state.provider = .local
        state.localModelID = "small"

        let envMissingModel = AppDelegate.SetupEnvironment(
            microphoneDenied: { false },
            accessibilityTrusted: { true },
            isLocalModelDownloaded: { _ in false }
        )
        let delegate = AppDelegate(state: state, setupEnvironment: envMissingModel)
        let menu = NSMenu()
        delegate.menuWillOpen(menu)

        XCTAssertEqual(menu.items.first?.title, "Model small is not downloaded — Download…")
        XCTAssertEqual(menu.items.first?.representedObject as? AppState.SettingsTab, .recognition)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertEqual(menu.items[2].title, "Start Dictation")

        let appearance = delegate.statusItemAppearance()
        XCTAssertEqual(appearance.symbol, "waveform.badge.exclamationmark")
        XCTAssertTrue(appearance.label.contains("Model small is not downloaded"))

        let envMicDenied = AppDelegate.SetupEnvironment(
            microphoneDenied: { true },
            accessibilityTrusted: { false },
            isLocalModelDownloaded: { _ in false }
        )
        let micDelegate = AppDelegate(state: state, setupEnvironment: envMicDenied)
        XCTAssertEqual(micDelegate.setupProblem?.section, .general)
        XCTAssertEqual(micDelegate.setupProblem?.title, "Microphone access needed — Fix…")

        state.shutdown()
    }
}
