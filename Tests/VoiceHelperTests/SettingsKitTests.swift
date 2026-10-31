import AppKit
import Carbon
import Foundation
import SwiftUI
import XCTest
@testable import VoiceHelper

private final class ProbeURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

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

    @MainActor
    func testRecommendedModelAndOrderingFollowLanguage() {
        let air = MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8)
        XCTAssertEqual(ModelStore.LocalModel.recommended(for: "en", hardware: air), "base")
        XCTAssertEqual(ModelStore.LocalModel.recommended(for: "ru", hardware: air), "small")
        XCTAssertEqual(ModelStore.LocalModel.recommended(for: "auto", hardware: air), "small")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("voicehelper-models-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = ModelStore(directory: tempDir)

        let ruOrder = store.orderedRows(for: "ru", hardware: air).map(\.id)
        XCTAssertEqual(ruOrder, ["small", "large-v3-turbo", "medium", "base", "tiny"])

        let enOrder = store.orderedRows(for: "en", hardware: air).map(\.id)
        XCTAssertEqual(enOrder, ["base", "large-v3-turbo", "medium", "small", "tiny"])

        let pro = MacHardware(chipName: "Apple M3 Pro", isAppleSilicon: true, memoryGB: 18)
        XCTAssertEqual(store.orderedRows(for: "ru", hardware: pro).first?.id, "large-v3-turbo")
    }

    func testRecommendationFollowsChipAndMemory() {
        func pick(_ silicon: Bool, _ gb: Int, _ lang: String) -> String {
            ModelRecommendation.make(for: MacHardware(chipName: "X", isAppleSilicon: silicon, memoryGB: gb), language: lang).modelID
        }
        // Apple Silicon with 16 GB or more: most accurate model, any language.
        XCTAssertEqual(pick(true, 16, "ru"), "large-v3-turbo")
        XCTAssertEqual(pick(true, 64, "en"), "large-v3-turbo")
        // Apple Silicon under 16 GB: small, or base for English.
        XCTAssertEqual(pick(true, 8, "ru"), "small")
        XCTAssertEqual(pick(true, 8, "auto"), "small")
        XCTAssertEqual(pick(true, 8, "en"), "base")
        // Intel: light model regardless of memory, reason mentions cloud.
        XCTAssertEqual(pick(false, 32, "ru"), "base")
        let intel = ModelRecommendation.make(for: MacHardware(chipName: "Intel Core i7", isAppleSilicon: false, memoryGB: 16), language: "ru")
        XCTAssertTrue(intel.reason.contains("Intel Core i7, 16 GB"))
        XCTAssertTrue(intel.reason.contains("Cloud"))
    }

    func testChipDisplayName() {
        XCTAssertEqual(MacHardware.displayName(brand: "Apple M2 Pro", isAppleSilicon: true), "Apple M2 Pro")
        XCTAssertEqual(MacHardware.displayName(brand: "", isAppleSilicon: true), "Apple Silicon")
        XCTAssertEqual(MacHardware.displayName(brand: "Intel(R) Core(TM) i7-8850H CPU @ 2.60GHz", isAppleSilicon: false), "Intel Core i7")
        XCTAssertEqual(MacHardware.displayName(brand: "Intel(R) Xeon(R) W-3245", isAppleSilicon: false), "Intel")
    }

    func testProbeSendsKeyOnlyToCompleteAddresses() {
        XCTAssertTrue(ProviderProbe.isProbeableBaseURL("https://api.openai.com/v1"))
        XCTAssertTrue(ProviderProbe.isProbeableBaseURL(" https://api.groq.com/openai/v1/ "))
        XCTAssertTrue(ProviderProbe.isProbeableBaseURL("http://localhost:8080/v1"))
        XCTAssertTrue(ProviderProbe.isProbeableBaseURL("http://127.0.0.1:14683/v1"))
        XCTAssertFalse(ProviderProbe.isProbeableBaseURL("https://api"))
        XCTAssertFalse(ProviderProbe.isProbeableBaseURL("https://api."))
        XCTAssertFalse(ProviderProbe.isProbeableBaseURL("https://"))
        XCTAssertFalse(ProviderProbe.isProbeableBaseURL("http://api.example.com/v1"))
        XCTAssertFalse(ProviderProbe.isProbeableBaseURL("ftp://api.example.com"))
    }

    func testEngineCardsFollowReferenceOrder() {
        XCTAssertEqual(STTProvider.cardOrder, [.local, .openai, .deepgram])
    }

    func testProviderProbeHandlesSuccessRejectedAndOffline() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProbeURLProtocol.self]
        let session = URLSession(configuration: config)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        ProbeURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepgram.com/v1/projects")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Token dg-secret")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("{}".utf8))
        }
        let ok = await ProviderProbe.check(provider: .deepgram, key: "dg-secret", model: "nova-3", session: session, now: now)
        XCTAssertEqual(ok, .ok(model: "nova-3", at: now))

        ProbeURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-bad")
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let rejected = await ProviderProbe.check(provider: .openai, key: "sk-bad", baseURL: "https://api.openai.com/v1/", model: "whisper-1", session: session, now: now)
        XCTAssertEqual(rejected, .rejected(code: 401))

        ProbeURLProtocol.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }
        let offline = await ProviderProbe.check(provider: .openai, key: "sk-any", baseURL: "https://api.groq.com/openai/v1", model: "whisper-large-v3-turbo", session: session, now: now)
        XCTAssertEqual(offline, .offline(host: "api.groq.com"))
    }

    @MainActor
    func testShortcutConflictsDetectSystemDuplicateAndMissingModifier() {
        let spotlight = Hotkey(keyCode: 49, modifiers: UInt32(cmdKey))
        let inputSwitch = Hotkey(keyCode: 49, modifiers: UInt32(controlKey))
        XCTAssertEqual(spotlight.knownSystemOwner, "Spotlight")
        XCTAssertEqual(inputSwitch.knownSystemOwner, "input source switching")

        let manager = HotkeyManager(registerKey: { key, _, _ in
            key == spotlight ? OSStatus(eventHotKeyExistsErr) : noErr
        }, installHandler: false)

        let conflicts = manager.registerConflicts(
            toggle: spotlight,
            pushToTalk: Hotkey.toggleDefault,
            pasteLast: Hotkey.toggleDefault
        )
        XCTAssertEqual(conflicts[.toggle], ShortcutConflict(action: .toggle, kind: .system(knownOwner: "Spotlight"), keyDisplay: "⌘Space"))
        XCTAssertEqual(conflicts[.toggle]?.tone, .failure)
        XCTAssertTrue(conflicts[.toggle]?.message.contains("Spotlight") == true)

        XCTAssertEqual(conflicts[.pasteLast], ShortcutConflict(action: .pasteLast, kind: .duplicate(otherAction: .pushToTalk), keyDisplay: "⌥Space"))
        XCTAssertEqual(conflicts[.pasteLast]?.tone, .attention)

        let missing = ShortcutConflict(action: .toggle, kind: .missingModifier, keyDisplay: "")
        XCTAssertEqual(missing.tone, .attention)
        XCTAssertTrue(missing.message.contains("F-key"))
    }

    @MainActor
    func testSettingsSplitViewStaysWithinWindowBoundsWhenSwitchingToHistory() async {
        let state = AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "Нашел UI баг, когда переходишь на историю, меню слева смещается." },
            insertText: { _, _, _, _, _ in .requiresManualCopy(.notEditable) },
            sessionStore: temporaryStore()
        )
        defer { state.shutdown() }

        await runDictation(state)
        await state.dictations.refresh()
        state.dictations.warning = "Previous clipboard has not been restored yet."

        let host = NSHostingController(rootView: SettingsView(state: state))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 720, height: 540))
        window.contentMinSize = NSSize(width: 720, height: 540)
        window.layoutIfNeeded()
        defer { window.close() }

        for tab in [AppState.SettingsTab.general, .recognition, .insertion, .history, .shortcuts] {
            state.settingsTab = tab
            try? await Task.sleep(nanoseconds: 50_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
            guard let splitHost = window.contentView?.subviews.first else {
                XCTFail("Expected hosted NavigationSplitView subview for \(tab.rawValue)")
                continue
            }
            XCTAssertEqual(splitHost.frame.origin.y, 0, accuracy: 0.5, "Tab \(tab.rawValue) shifted split view vertically: \(splitHost.frame)")
            XCTAssertEqual(splitHost.frame.height, 540, accuracy: 0.5, "Tab \(tab.rawValue) overflowed window height: \(splitHost.frame)")
        }
    }
}
