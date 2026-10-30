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
    }
}
