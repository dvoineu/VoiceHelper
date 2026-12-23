import AppKit
import XCTest
@testable import Frazia

final class MenuControlPanelTests: XCTestCase {
    // MARK: - Panel Placement (#214)

    func testPlacementClampsInsideVisibleFrameAcrossMonitorsAndNotch() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 356, height: 540)

        // Anchor near far right edge of menu bar: panel must not overflow right edge.
        let rightAnchor = CGRect(x: 1410, y: 875, width: 24, height: 25)
        let rightFrame = MenuPanelPlacement.frame(for: size, anchorRect: rightAnchor, screenVisibleFrame: visible)
        XCTAssertLessThanOrEqual(rightFrame.maxX, visible.maxX - 8)
        XCTAssertGreaterThanOrEqual(rightFrame.minX, visible.minX + 8)
        XCTAssertLessThanOrEqual(rightFrame.maxY, visible.maxY)
        XCTAssertGreaterThanOrEqual(rightFrame.minY, visible.minY + 8)

        // Secondary monitor with negative origin coordinates.
        let secondVisible = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let leftAnchor = CGRect(x: -1910, y: 1055, width: 24, height: 25)
        let secondFrame = MenuPanelPlacement.frame(for: size, anchorRect: leftAnchor, screenVisibleFrame: secondVisible)
        XCTAssertGreaterThanOrEqual(secondFrame.minX, secondVisible.minX + 8)
        XCTAssertLessThanOrEqual(secondFrame.maxX, secondVisible.maxX - 8)

        // Missing anchor (e.g. auto-hidden menu bar) falls back cleanly to top-right.
        let fallback = MenuPanelPlacement.frame(for: size, anchorRect: nil, screenVisibleFrame: visible)
        XCTAssertEqual(fallback.maxX, visible.maxX - 8, accuracy: 1)
        XCTAssertGreaterThanOrEqual(fallback.minY, visible.minY + 8)
    }

    // MARK: - Honest Status Header (#215)

    func testStatusHeaderIsHonestAboutOfflineVsCloudAndSetupProblems() {
        let localIdle = MenuPanelModel.statusHeader(phase: .idle, provider: .local, hasSetupProblem: false)
        XCTAssertTrue(localIdle.showsOfflineBadge)
        XCTAssertEqual(localIdle.tone, .success)
        XCTAssertTrue(localIdle.text.contains("offline"))

        let openAIIdle = MenuPanelModel.statusHeader(phase: .idle, provider: .openai, hasSetupProblem: false)
        XCTAssertFalse(openAIIdle.showsOfflineBadge)
        XCTAssertFalse(openAIIdle.text.contains("offline"))
        XCTAssertTrue(openAIIdle.text.contains("OpenAI"))

        let deepgramIdle = MenuPanelModel.statusHeader(phase: .idle, provider: .deepgram, hasSetupProblem: false)
        XCTAssertFalse(deepgramIdle.showsOfflineBadge)
        XCTAssertTrue(deepgramIdle.text.contains("Deepgram"))

        let problem = MenuPanelModel.statusHeader(phase: .idle, provider: .local, hasSetupProblem: true)
        XCTAssertEqual(problem.tone, .attention)
        XCTAssertFalse(problem.showsOfflineBadge)

        let recording = MenuPanelModel.statusHeader(phase: .recording, provider: .local, hasSetupProblem: false)
        XCTAssertEqual(recording.tone, .recording)
    }

    // MARK: - Scenario Cards (#216)

    func testScenarioCardsReflectHardwareLimitsDownloadsAndActiveSelection() {
        let mac8GB = MacHardware(chipName: "Apple M1", isAppleSilicon: true, memoryGB: 8)
        let mac24GB = MacHardware(chipName: "Apple M4", isAppleSilicon: true, memoryGB: 24)
        let intel = MacHardware(chipName: "Intel Core i7", isAppleSilicon: false, memoryGB: 16)
        let downloaded8: Set<String> = ["small", "large-v3-turbo"]

        let cards8 = MenuScenarioCardModel.makeAll(
            hardware: mac8GB,
            activePreset: .balanced,
            isDownloaded: { downloaded8.contains($0) },
            remainingDownloadBytes: { _ in 2_400_000_000 }
        )
        XCTAssertEqual(cards8.count, 4)
        XCTAssertTrue(cards8.first { $0.preset == .balanced }?.isActive == true)
        XCTAssertEqual(cards8.first { $0.preset == .ultraFast }?.availability, .ready)
        if case .needsDownload(let size) = cards8.first(where: { $0.preset == .highAccuracy })?.availability {
            XCTAssertFalse(size.isEmpty)
        } else {
            XCTFail("Expected highAccuracy on 8 GB with missing Qwen model to require download")
        }
        if case .unsupported(_, let badge) = cards8.first(where: { $0.preset == .maximumAccuracy })?.availability {
            XCTAssertTrue(badge.contains("16"))
        } else {
            XCTFail("Expected maximumAccuracy to be unsupported on 8 GB Mac")
        }

        // 24 GB Mac with active preset download shows live progress.
        let cards24 = MenuScenarioCardModel.makeAll(
            hardware: mac24GB,
            activePreset: .ultraFast,
            isDownloaded: { $0 == "large-v3-turbo" },
            remainingDownloadBytes: { _ in 4_000_000_000 },
            activeDownload: (.maximumAccuracy, 0.42)
        )
        XCTAssertEqual(cards24.first { $0.preset == .maximumAccuracy }?.availability, .downloading(progress: 0.42))
        XCTAssertTrue(cards24.first { $0.preset == .highAccuracy }?.isRecommended == true)

        // Intel Mac marks MLX presets unsupported with Apple Silicon badge.
        let intelCards = MenuScenarioCardModel.makeAll(
            hardware: intel,
            activePreset: .ultraFast,
            isDownloaded: { _ in true },
            remainingDownloadBytes: { _ in 0 }
        )
        if case .unsupported(_, let badge) = intelCards.first(where: { $0.preset == .highAccuracy })?.availability {
            XCTAssertEqual(badge, "Apple Silicon")
        } else {
            XCTFail("Expected highAccuracy unsupported on Intel")
        }
    }

    // MARK: - Language Chips (#217)

    func testVisibleLanguageChipsIncludeAutoAndActiveLanguage() {
        let chips = MenuPanelModel.visibleLanguageChips(currentCode: "ja", recentCodes: ["ru", "en", "de"])
        XCTAssertEqual(chips.map(\.code), ["auto", "ja", "ru", "en"])

        let autoChips = MenuPanelModel.visibleLanguageChips(currentCode: "auto", recentCodes: ["fr", "es"])
        XCTAssertEqual(autoChips.first?.code, "auto")
        XCTAssertEqual(autoChips.count, 4)
        XCTAssertTrue(autoChips.map(\.code).contains("fr"))
        XCTAssertTrue(autoChips.map(\.code).contains("es"))
    }

    // MARK: - Mini-Feed & Honest Retention Captions (#218)

    func testRecentDictationsFiltersEmptyTextAndLimitsToThree() {
        let now = Date()
        let config = SavedRecognitionConfig(provider: .local, model: "small", language: "ru", endpoint: nil)
        var empty = SavedDictation(id: UUID(), createdAt: now, config: config)
        empty.status = .ready
        empty.rawText = "   "
        let valid: [SavedDictation] = (0..<5).map { idx in
            let ts = now.addingTimeInterval(Double(-idx * 60))
            var record = SavedDictation(id: UUID(), createdAt: ts, config: config)
            record.status = .ready
            record.rawText = "Text \(idx)"
            record.text = "Text \(idx)"
            record.targetApp = TargetApp(name: "App\(idx)", bundleID: nil)
            return record
        }
        let result = MenuPanelModel.recentDictations(from: [empty] + valid, limit: 3)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.map(\.bestText), ["Text 0", "Text 1", "Text 2"])
    }

    func testRetentionCaptionMatchesEachDictationRetentionPolicy() {
        let off = MenuPanelModel.retentionCaption(for: .off)
        let oneDay = MenuPanelModel.retentionCaption(for: .oneDay)
        let sevenDays = MenuPanelModel.retentionCaption(for: .sevenDays)

        XCTAssertTrue(off.contains("memory"))
        XCTAssertTrue(oneDay.contains("24 hours"))
        XCTAssertTrue(sevenDays.contains("7 days"))
        XCTAssertNotEqual(off, oneDay)
        XCTAssertNotEqual(oneDay, sevenDays)
    }

    // MARK: - Panel Controller Keyboard & Screen Capture Privacy (#214, #218)

    @MainActor
    func testPanelControllerExcludesScreenSharingAndHandlesEscAndOptionDigitPaste() async {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Первый текст" }, insertText: { _, _, _, _, _ in .inserted },
            sessionStore: temporaryStore())
        defer { state.shutdown() }
        await runDictation(state)

        var pasted: SavedDictation?
        var cancelled = false
        let updates = UpdateController(state: state, startSparkle: false)
        let controller = MenuPanelController(
            state: state,
            updates: updates,
            actions: .init(
                setupProblem: { nil },
                isMicrophoneDenied: { false },
                onToggleDictation: {},
                onCancelDictation: { cancelled = true },
                onFixProblem: { _ in },
                onSelectPreset: { _ in },
                onOpenRecognitionSettings: {},
                onPasteRecord: { pasted = $0 },
                onCopyRecord: { _ in },
                onOpenDictations: {},
                onOpenSettings: {},
                onOpenCommandPalette: {},
                onCheckForUpdates: {},
                onOpenOnboarding: {},
                onOpenClassicMenu: {},
                onQuit: {}
            )
        )

        controller.show(relativeTo: nil)
        XCTAssertTrue(controller.isShown)
        XCTAssertEqual(controller.panel?.sharingType, NSWindow.SharingType.none)

        // Esc while recording cancels dictation instead of dismissing silently.
        state.phase = .recording
        if let escEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        ) {
            XCTAssertTrue(controller.handleKeyEvent(escEvent))
            XCTAssertTrue(cancelled)
            XCTAssertTrue(controller.isShown)
        }

        // ⌥1 while idle pastes the newest dictation and closes the panel.
        state.phase = .idle
        if let opt1 = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0,
            windowNumber: 0, context: nil, characters: "¡", charactersIgnoringModifiers: "1",
            isARepeat: false, keyCode: 18
        ) {
            XCTAssertTrue(controller.handleKeyEvent(opt1))
            XCTAssertEqual(pasted?.bestText, "Первый текст")
            XCTAssertFalse(controller.isShown)
        }

        // Reopen and verify Esc while idle closes the panel.
        controller.show(relativeTo: nil)
        if let escEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        ) {
            XCTAssertTrue(controller.handleKeyEvent(escEvent))
            XCTAssertFalse(controller.isShown)
        }
    }
}
