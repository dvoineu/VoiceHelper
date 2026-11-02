import XCTest
@testable import Frazia

@MainActor
final class AnalyticsClientTests: XCTestCase {
    func testConsentAndFirstObservation() throws {
        let suite = "analytics-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var starts = 0
        var stops = 0
        var events: [(String, [String: Any])] = []
        let client = AnalyticsClient(defaults: defaults, startSDK: { starts += 1 },
                                     captureEvent: { events.append(($0, $1)) },
                                     stopSDK: { stops += 1 }, resumeSDK: {})
        client.resume(installClass: .unknown)
        XCTAssertEqual(starts, 0)
        XCTAssertTrue(events.isEmpty)
        client.enable(installClass: .existing)
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.0, "app_first_observed")
        XCTAssertEqual(events.first?.1["install_class"] as? String, "existing")
        client.resume(installClass: .new)
        XCTAssertEqual(events.count, 1)
        client.disable()
        XCTAssertFalse(client.isEnabled)
        XCTAssertEqual(stops, 1)
    }
}
