import XCTest
import AppKit
import ApplicationServices
@testable import Frazia

final class SettingsMigrationTests: XCTestCase {
    @MainActor
    func testRebrandedAppUsesBuild4StorageLocations() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        XCTAssertEqual(SessionStore.standard(retention: .off).directory.path,
                       support.appendingPathComponent("VoiceHelper/Dictations").path)
        XCTAssertEqual(ModelStore().directory.path,
                       support.appendingPathComponent("VoiceHelper/Models").path)
        XCTAssertEqual(KeychainStore.service, "dev.voicehelper.VoiceHelper")
    }

    func testReliabilityReplacesVerifyInsertedText() {
        XCTAssertEqual(InsertionReliability.migrated(stored: nil, legacyVerify: true), .strict)
        XCTAssertEqual(InsertionReliability.migrated(stored: nil, legacyVerify: false), .balanced)
        XCTAssertEqual(InsertionReliability.migrated(stored: "fast", legacyVerify: true), .fast)
        XCTAssertEqual(InsertionReliability.migrated(stored: "unknown", legacyVerify: false), .balanced)
        XCTAssertTrue(InsertionReliability.strict.verifies)
        XCTAssertFalse(InsertionReliability.balanced.verifies); XCTAssertFalse(InsertionReliability.balanced.relaxedTarget)
        XCTAssertTrue(InsertionReliability.fast.relaxedTarget); XCTAssertFalse(InsertionReliability.fast.verifies)
    }

    @MainActor
    func testReliabilitySetsTheVerificationFlag() {
        let state = AppState(recorder: EpicRecorder(), systemIntegration: false)
        state.insertionReliability = .strict
        XCTAssertTrue(state.verifyInsertedText)
        state.insertionReliability = .fast
        XCTAssertFalse(state.verifyInsertedText)
        state.shutdown()
    }

    @MainActor
    func testSettingsSectionsReplaceTheOldTabs() {
        XCTAssertEqual(AppState.SettingsTab.allCases, [
            .general, .microphone, .recognition, .insertion, .apps, .dictionary, .history, .shortcuts
        ])
        XCTAssertEqual(AppState.SettingsTab.visible, [
            .general, .microphone, .recognition, .insertion, .history, .shortcuts
        ])
        XCTAssertEqual(Set(AppState.SettingsTab.allCases.map(\.title)).count, AppState.SettingsTab.allCases.count)
        XCTAssertEqual(AppState.SettingsTab.migrated(stored: "recognition"), .recognition)
        XCTAssertEqual(AppState.SettingsTab.migrated(stored: "microphone"), .microphone)
        XCTAssertEqual(AppState.SettingsTab.migrated(stored: "apps"), .general)
        XCTAssertEqual(AppState.SettingsTab.migrated(stored: "dictionary"), .general)
        XCTAssertEqual(AppState.SettingsTab.migrated(stored: "unknown"), .general)
        XCTAssertEqual(AppState.SettingsTab.migrated(stored: nil), .general)
    }

    func testInterfaceLanguageUpdatesAndClearsAppleLanguages() {
        let suiteName = "vh-lang-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(InterfaceLanguage.current(defaults: defaults), .system)
        InterfaceLanguage.apply(.ru, defaults: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["ru"])
        XCTAssertEqual(InterfaceLanguage.current(defaults: defaults), .ru)
        InterfaceLanguage.apply(.en, defaults: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["en"])
        XCTAssertEqual(InterfaceLanguage.current(defaults: defaults), .en)
        InterfaceLanguage.apply(.system, defaults: defaults)
        XCTAssertNil(defaults.string(forKey: "interfaceLanguage"))
        XCTAssertEqual(InterfaceLanguage.current(defaults: defaults), .system)
    }

    @MainActor
    func testFastReliabilityAcceptsAMovedCaretInTheSameApp() async throws {
        let element = AXUIElementCreateApplication(11)
        func target(_ location: Int) -> InsertionTarget {
            .init(pid: 11, bundleID: "test.editor", element: element, window: nil,
                  selection: NSRange(location: location, length: 0), editable: true, secure: false, axWritable: true)
        }
        var writes = 0
        let client = InsertionClient(capture: { .target(target(40)) }, replace: { _, _, _ in writes += 1; return true },
            verify: { _, _, _ in false }, preparePaste: { _ in {} }, postUnicode: { _, _ in })
        let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
        let strict = try await TextInjector.insert("x", method: .accessibility, restoreClipboard: true,
            target: .target(target(3)), client: client, pasteboard: board, clipboard: ClipboardRestoration())
        XCTAssertEqual(strict, .requiresManualCopy(.focusChanged)); XCTAssertEqual(writes, 0)
        let fast = try await TextInjector.insert("x", method: .accessibility, restoreClipboard: true,
            target: .target(target(3)), client: client, pasteboard: board, clipboard: ClipboardRestoration(), relaxedTarget: true)
        XCTAssertEqual(fast, .attemptedUnverified); XCTAssertEqual(writes, 1)
    }
}
