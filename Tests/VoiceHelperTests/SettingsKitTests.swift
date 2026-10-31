import XCTest
@testable import VoiceHelper

final class SettingsKitTests: XCTestCase {
    func testHistoryStatusTonesFollowReferenceRoles() {
        XCTAssertEqual(SavedDictation.HistoryStatus.inserted.tone, .success)
        XCTAssertEqual(SavedDictation.HistoryStatus.notInserted.tone, .attention)
        XCTAssertEqual(SavedDictation.HistoryStatus.interrupted.tone, .failure)
        XCTAssertEqual(SavedDictation.HistoryStatus.failed.tone, .failure)
        XCTAssertEqual(SavedDictation.HistoryStatus.unconfirmed.tone, .neutral)
        XCTAssertEqual(SavedDictation.HistoryStatus.inProgress.tone, .neutral)
        XCTAssertEqual(SavedDictation.HistoryStatus.ready.tone, .neutral)
    }

    func testKeyCapSpokenNamesExpandModifiersAndSpecialKeys() {
        XCTAssertEqual(Hotkey.spokenName("⌥ Space"), "Option Space")
        XCTAssertEqual(Hotkey.spokenName("⌥Space"), "Option Space")
        XCTAssertEqual(Hotkey.spokenName("⌥ ⇧ V"), "Option Shift V")
        XCTAssertEqual(Hotkey.spokenName("esc"), "Escape")
        XCTAssertEqual(Hotkey.spokenName("⇧"), "Shift")
        XCTAssertEqual(Hotkey.spokenName("⌘ Space"), "Command Space")
        XCTAssertEqual(Hotkey.toggleDefault.keyCapDisplay, "⌥ Space")
        XCTAssertEqual(Hotkey.pasteLastDefault.keyCapDisplay, "⌥ ⇧ V")
    }

    func testLevelMeterSegmentsAreGreenUpToSeventyPercentAndAmberAbove() {
        XCTAssertEqual(LevelMeter.segmentCount, 24)
        for index in 0..<17 {
            XCTAssertEqual(LevelMeter.segmentTone(for: index), .success, "segment \(index)")
        }
        for index in 17..<24 {
            XCTAssertEqual(LevelMeter.segmentTone(for: index), .attention, "segment \(index)")
        }
    }
}
