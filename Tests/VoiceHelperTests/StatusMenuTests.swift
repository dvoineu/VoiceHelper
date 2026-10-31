import XCTest
import AppKit
import Carbon
@testable import VoiceHelper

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
        XCTAssertEqual(menu.items.first(where: { $0.title == "Paste Last Dictation" })?.isEnabled, false)
        XCTAssertNil(menu.items.first(where: { $0.title.hasPrefix("Last ·") }))
        XCTAssertNotNil(menu.items.first(where: { $0.title.hasPrefix("Microphone: ") && $0.submenu != nil }))
        XCTAssertNotNil(menu.items.first(where: { $0.title.hasPrefix("Whisper ") && $0.submenu != nil }))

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
