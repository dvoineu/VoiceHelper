import XCTest
@testable import Frazia

@MainActor
final class AnalyticsHandoffTests: XCTestCase {
    func testHandoffRequiresConsentAndValidSingleUseState() throws {
        let state = UUID(), visitor = UUID()
        let handoff = AnalyticsHandoff(now: { Date(timeIntervalSince1970: 0) }, newState: { state })
        XCTAssertNil(handoff.begin(consented: false))
        XCTAssertEqual(handoff.begin(consented: true), state)
        let valid = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)"))
        let wrong = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(UUID())&visitor=\(visitor)"))
        XCTAssertNil(handoff.consume(wrong, consented: true))
        XCTAssertNil(handoff.consume(valid, consented: false))
        XCTAssertNil(handoff.consume(valid, consented: true))
        _ = handoff.begin(consented: true)
        XCTAssertEqual(handoff.consume(valid, consented: true), visitor)
        XCTAssertNil(handoff.consume(valid, consented: true))
    }

    func testExpiredAndMalformedHandoffsAreRejected() throws {
        var clock = Date(timeIntervalSince1970: 0)
        let state = UUID(), visitor = UUID()
        let handoff = AnalyticsHandoff(now: { clock }, newState: { state })
        _ = handoff.begin(consented: true)
        let extra = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)&state=\(state)"))
        XCTAssertNil(handoff.consume(extra, consented: true))
        clock = clock.addingTimeInterval(600)
        let expired = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)"))
        XCTAssertNil(handoff.consume(expired, consented: true))
    }

    func testDevelopmentSchemeRejectsProductionURLAndAcceptsDevURL() throws {
        let state = UUID(), visitor = UUID()
        let handoff = AnalyticsHandoff(scheme: "frazia-dev", now: { Date(timeIntervalSince1970: 0) }, newState: { state })
        _ = handoff.begin(consented: true)
        let prodURL = try XCTUnwrap(URL(string: "frazia://analytics-link?state=\(state)&visitor=\(visitor)"))
        let devURL = try XCTUnwrap(URL(string: "frazia-dev://analytics-link?state=\(state)&visitor=\(visitor)"))
        XCTAssertNil(handoff.consume(prodURL, consented: true))
        XCTAssertEqual(handoff.consume(devURL, consented: true), visitor)
    }
}
