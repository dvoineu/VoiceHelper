import XCTest
@testable import Frazia

@MainActor
final class AnalyticsClientTests: XCTestCase {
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
}
