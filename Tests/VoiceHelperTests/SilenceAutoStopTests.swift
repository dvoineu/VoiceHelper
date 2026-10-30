import XCTest
@testable import VoiceHelper

final class SilenceAutoStopTests: XCTestCase {
    private let frame: TimeInterval = 0.05

    /// Feeds `seconds` of a constant level and returns every decision.
    private func feed(_ detector: inout SilenceAutoStop, level: Float, seconds: TimeInterval, from start: inout TimeInterval) -> [SilenceAutoStop.Decision] {
        var decisions: [SilenceAutoStop.Decision] = []
        let frames = Int((seconds / frame).rounded())
        for _ in 0..<frames {
            decisions.append(detector.feed(level, at: start))
            start += frame
        }
        return decisions
    }

    func testShortPauseBetweenPhrasesDoesNotStop() {
        var detector = SilenceAutoStop(silence: 2)
        var t: TimeInterval = 0
        var all = feed(&detector, level: 0.5, seconds: 1, from: &t)
        all += feed(&detector, level: 0.01, seconds: 1.2, from: &t)
        all += feed(&detector, level: 0.5, seconds: 1, from: &t)
        XCTAssertFalse(all.contains(.stop))
        XCTAssertTrue(detector.heardSpeech)
    }

    func testPauseLongerThanTheDelayStops() {
        var detector = SilenceAutoStop(silence: 1.5)
        var t: TimeInterval = 0
        _ = feed(&detector, level: 0.5, seconds: 1, from: &t)
        let pause = feed(&detector, level: 0.01, seconds: 2, from: &t)
        guard let stopIndex = pause.firstIndex(of: .stop) else { return XCTFail("no auto-stop") }
        // Smoothing adds at most a few frames to the configured delay.
        XCTAssertEqual(Double(stopIndex) * frame, 1.5, accuracy: 0.45)
    }

    func testOnlySilenceNeverStops() {
        var detector = SilenceAutoStop(silence: 1.5)
        var t: TimeInterval = 0
        XCTAssertFalse(feed(&detector, level: 0.01, seconds: 20, from: &t).contains(.stop))
        XCTAssertFalse(detector.heardSpeech)
    }

    func testCountdownPrecedesTheStopAndSpeechResetsIt() {
        var detector = SilenceAutoStop(silence: 2)
        var t: TimeInterval = 0
        _ = feed(&detector, level: 0.5, seconds: 1, from: &t)
        let pause = feed(&detector, level: 0.01, seconds: 1.8, from: &t)
        let countdown = pause.compactMap { decision -> Double? in
            if case .countdown(let remaining) = decision { return remaining }
            return nil
        }
        XCTAssertFalse(countdown.isEmpty)
        XCTAssertEqual(countdown, countdown.sorted(by: >), "the indicator only shrinks")
        XCTAssertTrue(countdown.allSatisfy { $0 > 0 && $0 <= 1 })
        // Speaking again resets the countdown; a later long pause still stops.
        let resumed = feed(&detector, level: 0.5, seconds: 0.5, from: &t)
        XCTAssertEqual(resumed.last, .listening)
        XCTAssertTrue(feed(&detector, level: 0.01, seconds: 3, from: &t).contains(.stop))
    }

    func testABriefClickIsNotSpeech() {
        var detector = SilenceAutoStop(silence: 1.5)
        var t: TimeInterval = 0
        _ = feed(&detector, level: 0.01, seconds: 1, from: &t)
        _ = feed(&detector, level: 0.6, seconds: 0.05, from: &t)
        XCTAssertFalse(feed(&detector, level: 0.01, seconds: 5, from: &t).contains(.stop))
    }

    func testSteadyBackgroundNoiseRaisesTheFloor() {
        var detector = SilenceAutoStop(silence: 1.5)
        var t: TimeInterval = 0
        // A fan at 0.04 before any speech.
        _ = feed(&detector, level: 0.04, seconds: 5, from: &t)
        XCTAssertGreaterThan(detector.noiseFloor, 0.03)
        _ = feed(&detector, level: 0.5, seconds: 1, from: &t)
        // Speech over the fan, then back to the fan only: still stops.
        XCTAssertTrue(feed(&detector, level: 0.04, seconds: 3, from: &t).contains(.stop))
    }

    func testDelaysAndDefault() {
        XCTAssertEqual(AutoStopDelay.allCases.map(\.rawValue), [0, 1.5, 2, 3])
        XCTAssertEqual(AutoStopDelay(rawValue: 0), .off)
        XCTAssertNil(AutoStopDelay(rawValue: 7))
    }
}
