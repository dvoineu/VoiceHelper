import XCTest
@testable import Frazia

@MainActor
final class AnalyticsHandoffTests: XCTestCase {
    func testHandoffRequiresAvailabilityAndValidSingleUseState() throws {
        let state = UUID(), visitor = UUID()
        let handoff = AnalyticsHandoff(now: { Date(timeIntervalSince1970: 0) }, newState: { state })
        XCTAssertNil(handoff.begin(analyticsAvailable: false))
        XCTAssertEqual(handoff.begin(analyticsAvailable: true), state)
        let valid = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)"))
        let wrong = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(UUID())&visitor=\(visitor)"))
        XCTAssertNil(handoff.consume(wrong, analyticsAvailable: true))
        XCTAssertNil(handoff.consume(valid, analyticsAvailable: false))
        XCTAssertNil(handoff.consume(valid, analyticsAvailable: true))
        _ = handoff.begin(analyticsAvailable: true)
        XCTAssertEqual(handoff.consume(valid, analyticsAvailable: true), visitor)
        XCTAssertNil(handoff.consume(valid, analyticsAvailable: true))
    }

    func testExpiredAndMalformedHandoffsAreRejected() throws {
        var clock = Date(timeIntervalSince1970: 0)
        let state = UUID(), visitor = UUID()
        let handoff = AnalyticsHandoff(now: { clock }, newState: { state })
        _ = handoff.begin(analyticsAvailable: true)
        let extra = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)&state=\(state)"))
        XCTAssertNil(handoff.consume(extra, analyticsAvailable: true))
        clock = clock.addingTimeInterval(600)
        let expired = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)"))
        XCTAssertNil(handoff.consume(expired, analyticsAvailable: true))
    }

    func testDevelopmentSchemeRejectsProductionURLAndAcceptsDevURL() throws {
        let state = UUID(), visitor = UUID()
        let handoff = AnalyticsHandoff(scheme: "frazia-dev", now: { Date(timeIntervalSince1970: 0) }, newState: { state })
        _ = handoff.begin(analyticsAvailable: true)
        let prodURL = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)"))
        let devURL = try XCTUnwrap(URL(string: "frazia-dev://analytics-link?state=\(state)&visitor=\(visitor)"))
        XCTAssertNil(handoff.consume(prodURL, analyticsAvailable: true))
        XCTAssertEqual(handoff.consume(devURL, analyticsAvailable: true), visitor)
    }
}
