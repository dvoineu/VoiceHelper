import AppKit
import Sparkle
import XCTest
@testable import Frazia

@MainActor
final class UpdateControllerTests: XCTestCase {
    private func testState() -> AppState {
        AppState(
            recorder: EpicRecorder(),
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in "test dictation" },
            insertText: { _, _, _, _, _ in .inserted },
            sessionStore: temporaryStore()
        )
    }

    private func testDefaults() throws -> (UserDefaults, String) {
        let suite = "update-controller-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    func testChannelDefaultsPersistenceAndAllowedSparkleChannels() throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = testState()
        defer { state.shutdown() }

        let controller = UpdateController(
            state: state,
            defaults: defaults,
            eligibility: .enabled(feedOverride: nil),
            startSparkle: false,
            arguments: []
        )
        XCTAssertEqual(controller.channel, .stable)
        XCTAssertEqual(controller.channel.allowedSparkleChannels, [])

        controller.channel = .beta
        XCTAssertEqual(defaults.string(forKey: UpdateChannel.defaultsKey), "beta")
        XCTAssertEqual(controller.channel.allowedSparkleChannels, ["beta"])

        let reloaded = UpdateController(
            state: state,
            defaults: defaults,
            eligibility: .enabled(feedOverride: nil),
            startSparkle: false,
            arguments: []
        )
        XCTAssertEqual(reloaded.channel, .beta)
    }

    func testUpdateEligibilityMatrix() {
        let devID = Permissions.SignatureKind.developerID(teamID: "5W9K96U25G")
        let prodID = AppIdentity.productionBundleID

        XCTAssertEqual(
            UpdateEligibility.evaluate(bundleID: prodID, signature: devID, installLocation: .applications, arguments: []),
            .enabled(feedOverride: nil)
        )
        XCTAssertEqual(
            UpdateEligibility.evaluate(bundleID: prodID, signature: devID, installLocation: .applications, arguments: ["--transcribe-test"]),
            .disabledDiagnostic
        )
        XCTAssertEqual(
            UpdateEligibility.evaluate(bundleID: AppIdentity.developmentBundleID, signature: devID, installLocation: .applications, arguments: []),
            .disabledDevelopmentBuild
        )
        XCTAssertEqual(
            UpdateEligibility.evaluate(bundleID: prodID, signature: .adhoc, installLocation: .applications, arguments: []),
            .disabledUnsignedBuild
        )
        XCTAssertEqual(
            UpdateEligibility.evaluate(bundleID: prodID, signature: .appleDevelopment(teamID: "TEAM"), installLocation: .applications, arguments: []),
            .disabledUnsignedBuild
        )
        for outside in [Permissions.InstallLocation.diskImage, .translocated, .downloads, .other("/tmp")] {
            XCTAssertEqual(
                UpdateEligibility.evaluate(bundleID: prodID, signature: devID, installLocation: outside, arguments: []),
                .disabledOutsideApplications
            )
        }

        let loopbackURL = URL(string: "http://127.0.0.1:9001/appcast.xml")!
        XCTAssertEqual(
            UpdateEligibility.evaluate(
                bundleID: prodID,
                signature: devID,
                installLocation: .other("/tmp/verify"),
                arguments: ["--sparkle-verify-feed", loopbackURL.absoluteString]
            ),
            .enabled(feedOverride: loopbackURL)
        )
        XCTAssertEqual(
            UpdateEligibility.evaluate(
                bundleID: prodID,
                signature: devID,
                installLocation: .applications,
                arguments: ["--sparkle-verify-feed", "https://example.com/appcast.xml"]
            ),
            .disabledUnsignedBuild
        )
        XCTAssertEqual(
            UpdateEligibility.evaluate(
                bundleID: prodID,
                signature: .adhoc,
                installLocation: .other("/tmp/verify"),
                arguments: ["--sparkle-verify-feed", loopbackURL.absoluteString]
            ),
            .disabledUnsignedBuild
        )
    }

    func testPostponesRelaunchDuringActiveDictationAndFiresOnceWhenIdle() async throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = testState()
        defer { state.shutdown() }
        let controller = UpdateController(
            state: state,
            defaults: defaults,
            eligibility: .enabled(feedOverride: nil),
            startSparkle: false,
            arguments: []
        )

        var immediateCalls = 0
        XCTAssertFalse(controller.handleRelaunchRequest { immediateCalls += 1 })
        XCTAssertEqual(immediateCalls, 0)
        XCTAssertFalse(controller.isInstallDeferredForDictation)

        for activePhase in [AppState.Phase.recording, .transcribing, .inserting] {
            state.phase = activePhase
            var deferredCalls = 0
            let deferred = expectation(description: "deferred install fires for \(activePhase)")
            XCTAssertTrue(controller.handleRelaunchRequest {
                deferredCalls += 1
                deferred.fulfill()
            })
            XCTAssertTrue(controller.isInstallDeferredForDictation)
            XCTAssertEqual(deferredCalls, 0)

            state.phase = .idle
            await fulfillment(of: [deferred], timeout: 1.0)
            XCTAssertEqual(deferredCalls, 1)
            XCTAssertFalse(controller.isInstallDeferredForDictation)
        }

        // Verify cancelling an active dictation still preserves existing saved dictations and triggers deferred install.
        await runDictation(state)
        let savedCountBeforeCancel = state.dictations.records.count
        XCTAssertEqual(savedCountBeforeCancel, 1)

        state.startDictation()
        await state.waitForStartup()
        var cancelTriggered = 0
        let cancelExpectation = expectation(description: "deferred install fires after cancel")
        XCTAssertTrue(controller.handleRelaunchRequest {
            cancelTriggered += 1
            cancelExpectation.fulfill()
        })
        state.cancelDictation()
        await fulfillment(of: [cancelExpectation], timeout: 1.0)
        XCTAssertEqual(cancelTriggered, 1)
        XCTAssertEqual(state.dictations.records.count, savedCountBeforeCancel)
    }

    func testRelaunchWaitsForDraftRemovalAndRechecksActivityAndAbort() async throws {
        for abort in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let removing = expectation(description: "store is removing the cancelled draft")
            let release = DispatchSemaphore(value: 0)
            let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey(), fault: { point, _ in
                guard case .remove = point else { return }
                removing.fulfill()
                if release.wait(timeout: .now() + 5) == .timedOut { XCTFail("Store was not released") }
            })
            let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
                                 sessionStore: store)
            defer { state.shutdown() }
            let updates = UpdateController(state: state, eligibility: .enabled(feedOverride: nil), startSparkle: false)
            state.startDictation()
            await state.waitForStartup()
            XCTAssertEqual(state.dictations.records.count, 1)
            let resumed = abort ? nil : expectation(description: "resume once the next session is idle")
            var calls = 0
            XCTAssertTrue(updates.handleRelaunchRequest {
                calls += 1
                XCTAssertTrue(state.dictations.records.isEmpty)
                resumed?.fulfill()
            })
            state.cancelDictation()
            await fulfillment(of: [removing], timeout: 2)
            XCTAssertEqual(calls, 0)
            if abort {
                updates.handleUpdateAbort(error: NSError(domain: SUSparkleErrorDomain,
                                                          code: Int(SUError.installationCanceledError.rawValue)))
            } else {
                state.phase = .recording
            }
            release.signal()
            await state.dictations.refresh()
            XCTAssertTrue(state.dictations.records.isEmpty)
            XCTAssertEqual(calls, 0)
            if let resumed {
                state.phase = .idle
                await fulfillment(of: [resumed], timeout: 2)
            }
            XCTAssertEqual(calls, abort ? 0 : 1)
            XCTAssertFalse(updates.isInstallDeferredForDictation)
        }
    }

    func testGentleReminderMenuAndStatusItemAppearance() throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = testState()
        defer { state.shutdown() }
        let updates = UpdateController(
            state: state,
            defaults: defaults,
            eligibility: .enabled(feedOverride: nil),
            startSparkle: false,
            arguments: []
        )
        let delegate = AppDelegate(state: state, updates: updates)
        let menu = NSMenu()

        XCTAssertEqual(delegate.statusItemAppearance().symbol, "waveform")
        XCTAssertEqual(delegate.statusItemAppearance().label, "Frazia")
        delegate.menuWillOpen(menu)
        XCTAssertNil(menu.items.first(where: { $0.title == "Check for Updates…" }))
        XCTAssertNotNil(menu.items.first(where: { $0.title == "More" })?.submenu?.items.first(where: { $0.title == "Check for Updates…" }))
        XCTAssertNil(menu.items.first(where: { $0.title.hasPrefix("Install Update ") }))

        updates.handleBackgroundUpdateFound(version: "1.2 (11)")
        XCTAssertTrue(delegate.statusItemAppearance().label.contains("1.2 (11)"))
        delegate.menuWillOpen(menu)
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Install Update 1.2 (11)…" }))
        XCTAssertNil(menu.items.first(where: { $0.title == "More" })?.submenu?.items.first(where: { $0.title == "Check for Updates…" }))

        updates.clearAvailableUpdate()
        XCTAssertEqual(delegate.statusItemAppearance().label, "Frazia")
        delegate.menuWillOpen(menu)
        XCTAssertNil(menu.items.first(where: { $0.title.hasPrefix("Install Update ") }))
        XCTAssertNotNil(menu.items.first(where: { $0.title == "More" })?.submenu?.items.first(where: { $0.title == "Check for Updates…" }))
    }

    func testAbortErrorHandlingIgnoresNoUpdateAndCancelButSurfacesRealErrors() throws {
        let (defaults, suite) = try testDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = testState()
        defer { state.shutdown() }
        let updates = UpdateController(
            state: state,
            defaults: defaults,
            eligibility: .enabled(feedOverride: nil),
            startSparkle: false,
            arguments: []
        )

        updates.handleUpdateAbort(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        XCTAssertNil(updates.lastUpdateError)

        updates.handleUpdateAbort(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationCanceledError.rawValue)))
        XCTAssertNil(updates.lastUpdateError)

        updates.handleUpdateAbort(error: NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.signatureError.rawValue),
            userInfo: [NSLocalizedDescriptionKey: "Invalid update signature"]
        ))
        XCTAssertEqual(updates.lastUpdateError, "Invalid update signature")
    }

    func testStagedBundleLocatorFiltersByBundleIDBuildAndExcludesHost() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("bundle-locator-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempRoot) }

        func makeApp(at appURL: URL, bundleID: String, build: String) throws {
            try fm.createDirectory(at: appURL.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleVersion": build]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: appURL.appendingPathComponent("Contents/Info.plist"))
        }

        let hostApp = tempRoot.appendingPathComponent("Host/Frazia.app")
        try makeApp(at: hostApp, bundleID: AppIdentity.productionBundleID, build: "12")
        let wrongBuild = tempRoot.appendingPathComponent("Cache/A/Frazia.app")
        try makeApp(at: wrongBuild, bundleID: AppIdentity.productionBundleID, build: "10")
        let wrongID = tempRoot.appendingPathComponent("Cache/B/Frazia.app")
        try makeApp(at: wrongID, bundleID: "com.example.Other", build: "12")
        let matchApp = tempRoot.appendingPathComponent("Cache/PersistentDownloads/sub/Frazia.app")
        try makeApp(at: matchApp, bundleID: AppIdentity.productionBundleID, build: "12")

        let located = BundleCodeSignatureValidator.locateStagedCandidateBundle(
            bundleIdentifier: AppIdentity.productionBundleID,
            expectedBuild: "12",
            excluding: hostApp,
            searchRoots: [tempRoot.appendingPathComponent("Host"), tempRoot.appendingPathComponent("Cache")]
        )
        XCTAssertEqual(located?.standardizedFileURL.path, matchApp.standardizedFileURL.path)

        let missing = BundleCodeSignatureValidator.locateStagedCandidateBundle(
            bundleIdentifier: AppIdentity.productionBundleID,
            expectedBuild: "99",
            excluding: hostApp,
            searchRoots: [tempRoot.appendingPathComponent("Host"), tempRoot.appendingPathComponent("Cache")]
        )
        XCTAssertNil(missing)
    }

    func testBundleCodeSignatureValidatorRejectsNonDeveloperIDAndValidatesMatchingHost() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("sig-validator-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tempRoot) }
        let fakeHost = tempRoot.appendingPathComponent("FakeHost.app")
        try fm.createDirectory(at: fakeHost.appendingPathComponent("Contents"), withIntermediateDirectories: true)

        XCTAssertThrowsError(try BundleCodeSignatureValidator.validateCandidateBundle(at: fakeHost, matchingHost: fakeHost)) { error in
            XCTAssertEqual(error as? BundleCodeSignatureValidator.ValidationError, .hostNotDeveloperID)
        }

        let installedProductionApp = URL(fileURLWithPath: "/Applications/Frazia.app")
        if Permissions.currentSignatureKind(bundleURL: installedProductionApp).isDeveloperID {
            let hasSparkle = fm.fileExists(
                atPath: installedProductionApp.appendingPathComponent("Contents/Frameworks/Sparkle.framework").path
            )
            if hasSparkle {
                XCTAssertNoThrow(
                    try BundleCodeSignatureValidator.validateCandidateBundle(at: installedProductionApp, matchingHost: installedProductionApp)
                )
            } else {
                XCTAssertThrowsError(
                    try BundleCodeSignatureValidator.validateCandidateBundle(at: installedProductionApp, matchingHost: installedProductionApp)
                ) { error in
                    XCTAssertEqual(error as? BundleCodeSignatureValidator.ValidationError, .missingSparkleFramework)
                }
            }
            let rogueApp = tempRoot.appendingPathComponent("Rogue.app")
            try fm.copyItem(at: installedProductionApp, to: rogueApp)
            let plistURL = rogueApp.appendingPathComponent("Contents/Info.plist")
            let data = try Data(contentsOf: plistURL)
            var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            plist["CFBundleVersion"] = "999"
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)

            XCTAssertThrowsError(
                try BundleCodeSignatureValidator.validateCandidateBundle(at: rogueApp, matchingHost: installedProductionApp)
            )
        }
    }
}
