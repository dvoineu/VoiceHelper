import XCTest
@testable import Frazia

@MainActor
final class AnalyticsClientTests: XCTestCase {
    func testInstallClassificationUsesOnlyPreexistingEvidence() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AnalyticsClient.classifyAtLaunch(defaults: defaults)
        XCTAssertEqual(AnalyticsClient.storedInstallClass(defaults: defaults), .unknown)
        defaults.set("completed", forKey: "onboarding.outcome")
        AnalyticsClient.classifyAtLaunch(defaults: defaults)
        XCTAssertEqual(AnalyticsClient.storedInstallClass(defaults: defaults), .unknown, "subsequent onboarding must not change the initial classification")
        defaults.removeObject(forKey: "analytics.installClass")
        AnalyticsClient.classifyAtLaunch(defaults: defaults)
        XCTAssertEqual(AnalyticsClient.storedInstallClass(defaults: defaults), .existing)
        XCTAssertNil(defaults.string(forKey: "analytics.installationID"))
    }

    func testConsentAndQueueRemoval() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.resume(installClass: .unknown)
        XCTAssertFalse(client.isEnabled)
        XCTAssertEqual(client.pendingCount, 0)
        client.enable(installClass: .existing)
        XCTAssertEqual(client.pendingCount, 1)
        XCTAssertNotNil(defaults.data(forKey: "analytics.queue"))
        XCTAssertNotNil(defaults.string(forKey: "analytics.installationID"))
        client.resume(installClass: .new)
        XCTAssertEqual(client.pendingCount, 1)
        client.disable()
        XCTAssertFalse(client.isEnabled)
        XCTAssertEqual(client.pendingCount, 0)
        XCTAssertNil(defaults.data(forKey: "analytics.queue"))
        XCTAssertNil(defaults.string(forKey: "analytics.installationID"))
    }

    func testQueueSurvivesRestartOnlyWhileAllowed() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AnalyticsClient(defaults: defaults, send: { _ in false })
        first.enable(installClass: .unknown)
        let restarted = AnalyticsClient(defaults: defaults, send: { _ in false })
        XCTAssertEqual(restarted.pendingCount, 1)
        restarted.disable()
        let disabled = AnalyticsClient(defaults: defaults, send: { _ in false })
        XCTAssertEqual(disabled.pendingCount, 0)
    }

    func testReenabledConsentStartsANewAnonymousObservation() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.enable(installClass: .unknown)
        let firstID = try XCTUnwrap(defaults.string(forKey: "analytics.installationID"))
        client.disable()
        XCTAssertNil(defaults.string(forKey: "analytics.installationID"))
        client.enable(installClass: .unknown)
        let secondID = try XCTUnwrap(defaults.string(forKey: "analytics.installationID"))
        XCTAssertNotEqual(firstID, secondID)
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events.map(\.name), ["app_first_observed"])
        XCTAssertEqual(events[0].distinctID, secondID)
        XCTAssertTrue(client.linkWebsiteVisitor(UUID()))
        client.disable()
    }

    func testSetupAndTrialAreExplicitAndContainNoDictationText() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.recordSetup(.completed)
        XCTAssertEqual(client.pendingCount, 0)
        client.enable(installClass: .unknown)
        client.recordSetup(.skipped)
        client.recordDictation(trial: true, delivery: .unverified)
        client.recordDictation(trial: false, delivery: .manual)
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events.map(\.name), ["app_first_observed", "setup_outcome", "dictation_finished", "dictation_finished"])
        XCTAssertEqual(events[1].properties["outcome"], "skipped")
        XCTAssertEqual(events[2].properties["context"], "trial")
        XCTAssertEqual(events[2].properties["delivery"], "unverified")
        XCTAssertEqual(events[3].properties["context"], "regular")
        XCTAssertEqual(events[3].properties["delivery"], "manual")
        XCTAssertNil(events[3].properties["text"])
        client.disable()
    }

    func testLinkRequestUsesExistingInstallationAndCannotRepeat() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        let visitor = UUID()
        XCTAssertFalse(client.linkWebsiteVisitor(visitor))
        client.enable(installClass: .unknown)
        XCTAssertTrue(client.linkWebsiteVisitor(visitor))
        XCTAssertFalse(client.linkWebsiteVisitor(visitor))
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events.last?.name, "$identify")
        XCTAssertEqual(events.last?.properties["$anon_distinct_id"], visitor.uuidString.lowercased())
        XCTAssertEqual(events.first?.distinctID, events.last?.distinctID)
        let linkEvent = try XCTUnwrap(events.last)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: AnalyticsClient.payload(for: linkEvent)) as? [String: Any])
        let properties = try XCTUnwrap(payload["properties"] as? [String: Any])
        XCTAssertEqual(payload["event"] as? String, "$identify")
        XCTAssertEqual(properties["distinct_id"] as? String, events.first?.distinctID)
        XCTAssertEqual(properties["$anon_distinct_id"] as? String, visitor.uuidString.lowercased())
        XCTAssertEqual(properties["$geoip_disable"] as? Bool, true)
        XCTAssertNil(properties["text"])
        client.disable()
    }

    func testFailureEventsUseBoundedCodesAndRespectConsent() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.recordDictationFailure(trial: false, stage: .recognition, code: "private details")
        XCTAssertEqual(client.pendingCount, 0)
        client.enable(installClass: .unknown)
        client.recordDictationFailure(trial: true, stage: .recognition, code: "http-503")
        client.recordDictationFailure(trial: false, stage: .recording, code: "private details")
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events[1].properties["error_code"], "service")
        XCTAssertEqual(events[1].properties["context"], "trial")
        XCTAssertEqual(events[1].name, "dictation_error")
        XCTAssertEqual(events[1].properties["stage"], "recognition")
        XCTAssertEqual(events[2].properties["error_code"], "other")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private details"))
        client.disable()
    }

    func testSetupErrorUsesOnlyTypedCategoriesAndRequiresConsent() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.recordSetupError(stage: .provider, code: .offline)
        client.recordSetupError(stage: .accessibility, code: .permissionNotGranted)
        client.recordSetupError(stage: .accessibility, code: .tccResetRequested)
        XCTAssertEqual(client.pendingCount, 0)
        client.enable(installClass: .unknown)
        client.recordSetupError(stage: .provider, code: .offline)
        client.recordSetupError(stage: .accessibility, code: .permissionNotGranted)
        client.recordSetupError(stage: .accessibility, code: .tccResetRequested)
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events.map(\.name), ["app_first_observed", "setup_error", "setup_error", "setup_error"])
        XCTAssertEqual(events[1].properties, ["stage": "provider", "error_code": "offline"])
        XCTAssertEqual(events[2].properties, ["stage": "accessibility", "error_code": "permission_not_granted"])
        XCTAssertEqual(events[3].properties, ["stage": "accessibility", "error_code": "tcc_reset_requested"])

        for accessibilityEvent in events[2...3] {
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: AnalyticsClient.payload(for: accessibilityEvent)) as? [String: Any])
            let properties = try XCTUnwrap(payload["properties"] as? [String: Any])
            XCTAssertEqual(
                Set(properties.keys),
                ["distinct_id", "schema_version", "source", "environment", "$geoip_disable", "stage", "error_code"]
            )
        }
        client.disable()
    }

    func testUnsuccessfulDictationsNeverReportSuccessfulRecognition() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.enable(installClass: .unknown)
        client.recordUnsuccessfulDictation(trial: false, outcome: .empty)
        client.recordUnsuccessfulDictation(trial: true, outcome: .cancelled)
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events[1].properties, ["context": "regular", "recognition": "empty", "delivery": "not_attempted"])
        XCTAssertEqual(events[2].properties, ["context": "trial", "recognition": "cancelled", "delivery": "not_attempted"])
        client.disable()
    }
}
