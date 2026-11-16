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

    func testFreshAndLegacyPreferencesCollectByDefault() throws {
        for legacyChoice in [nil, false, true] as [Bool?] {
            let suite = "analytics-test-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            if let legacyChoice { defaults.set(legacyChoice, forKey: "analytics.allowed") }
            let client = AnalyticsClient(defaults: defaults, send: { _ in false })
            defer { client.shutdown() }
            XCTAssertTrue(client.isEnabled)
            client.resume(installClass: .existing)
            client.resume(installClass: .unknown)
            client.recordSetup(.completed)
            client.recordDictation(trial: false, delivery: .verified)
            let events = try queuedEvents(in: defaults)
            XCTAssertEqual(events.map(\.name), ["app_first_observed", "setup_outcome", "dictation_finished"])
            XCTAssertEqual(events.first?.properties["install_class"], "existing")
            XCTAssertEqual(Set(events.map(\.distinctID)).count, 1)
        }
    }

    func testRestartPreservesQueueIdentityAndFirstObservation() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AnalyticsClient(defaults: defaults, send: { _ in false })
        first.resume(installClass: .unknown)
        first.recordDictation(trial: false, delivery: .manual)
        let original = try queuedEvents(in: defaults)
        first.shutdown()
        let restarted = AnalyticsClient(defaults: defaults, send: { _ in false })
        defer { restarted.shutdown() }
        restarted.resume(installClass: .existing)
        let afterRestart = try queuedEvents(in: defaults)
        XCTAssertEqual(restarted.pendingCount, 2)
        XCTAssertEqual(afterRestart.map(\.uuid), original.map(\.uuid))
        XCTAssertEqual(afterRestart.map(\.distinctID), original.map(\.distinctID))
        XCTAssertEqual(afterRestart.map(\.timestamp), original.map(\.timestamp))
        XCTAssertEqual(afterRestart.filter { $0.name == "app_first_observed" }.count, 1)
    }

    func testUpgradePreservesPreviouslyObservedInstallation() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let existingID = UUID().uuidString.lowercased()
        defaults.set(existingID, forKey: "analytics.installationID")
        defaults.set(true, forKey: "analytics.firstObserved")
        defaults.set(true, forKey: "analytics.linkRequested")
        defaults.set(false, forKey: "analytics.allowed")
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        defer { client.shutdown() }
        client.resume(installClass: .existing)
        client.recordDictation(trial: false, delivery: .verified)
        let events = try queuedEvents(in: defaults)
        XCTAssertEqual(events.map(\.name), ["dictation_finished"])
        XCTAssertEqual(events.first?.distinctID, existingID)
        XCTAssertFalse(client.linkWebsiteVisitor(UUID()), "an existing link must not be repeated")
    }

    func testUnavailableClientDoesNotChangeStorageOrDeliver() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "analytics.allowed")
        let before = defaults.dictionaryRepresentation() as NSDictionary
        let client = AnalyticsClient(defaults: defaults, available: false, send: { _ in
            XCTFail("unavailable clients must never deliver events")
            return true
        })
        client.resume(installClass: .unknown)
        client.recordSetup(.completed)
        client.recordSetupError(stage: .provider, code: .offline)
        client.recordDictation(trial: false, delivery: .verified)
        client.recordDictationFailure(trial: false, stage: .recognition, code: "timeout")
        XCTAssertFalse(client.linkWebsiteVisitor(UUID()))
        client.shutdown()
        XCTAssertFalse(client.isEnabled)
        XCTAssertEqual(client.pendingCount, 0)
        XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before)
    }

    func testOfflineQueueStaysBounded() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        defer { client.shutdown() }
        client.resume(installClass: .unknown)
        for _ in 0..<150 { client.recordDictation(trial: false, delivery: .verified) }
        XCTAssertEqual(client.pendingCount, 100)
        XCTAssertEqual(try queuedEvents(in: defaults).count, 100)
    }

    private func queuedEvents(in defaults: UserDefaults) throws -> [AnalyticsClient.Event] {
        guard let data = defaults.data(forKey: "analytics.queue") else { return [] }
        return try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
    }

    func testLaunchDeliversWithoutAnOptInAction() async throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "analytics.allowed")
        let delivered = expectation(description: "first observation delivered")
        let client = AnalyticsClient(defaults: defaults, send: { event in
            XCTAssertEqual(event.name, "app_first_observed")
            delivered.fulfill()
            return true
        })
        defer { client.shutdown() }
        client.resume(installClass: .existing)
        await fulfillment(of: [delivered], timeout: 2)
    }

    func testSetupAndTrialAreExplicitAndContainNoDictationText() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.resume(installClass: .unknown)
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
        client.shutdown()
    }

    func testLinkRequestUsesExistingInstallationAndCannotRepeat() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        let visitor = UUID()
        XCTAssertFalse(client.linkWebsiteVisitor(visitor))
        client.resume(installClass: .unknown)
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
        client.shutdown()
    }

    func testFailureEventsUseBoundedCodesByDefault() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.resume(installClass: .unknown)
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
        client.shutdown()
    }

    func testSetupErrorUsesOnlyTypedCategoriesByDefault() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.resume(installClass: .unknown)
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
        client.shutdown()
    }

    func testUnsuccessfulDictationsNeverReportSuccessfulRecognition() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = AnalyticsClient(defaults: defaults, send: { _ in false })
        client.resume(installClass: .unknown)
        client.recordUnsuccessfulDictation(trial: false, outcome: .empty)
        client.recordUnsuccessfulDictation(trial: true, outcome: .cancelled)
        let data = try XCTUnwrap(defaults.data(forKey: "analytics.queue"))
        let events = try JSONDecoder().decode([AnalyticsClient.Event].self, from: data)
        XCTAssertEqual(events[1].properties, ["context": "regular", "recognition": "empty", "delivery": "not_attempted"])
        XCTAssertEqual(events[2].properties, ["context": "trial", "recognition": "cancelled", "delivery": "not_attempted"])
        client.shutdown()
    }
}
