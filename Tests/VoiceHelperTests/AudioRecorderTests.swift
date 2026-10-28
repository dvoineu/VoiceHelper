import XCTest
import AVFoundation
@testable import VoiceHelper

final class AudioRecorderTests: XCTestCase {
    func testStereoSpeechInRightChannelIsNotLostWhenConvertingToMono() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let capture = try AudioCaptureBuffer(format: format, onLevel: nil, onChunk: nil, onInterruption: { _ in XCTFail("Valid stereo input rejected") })
        let input = try Self.buffer(format: format, frames: 48000)
        input.floatChannelData![0].update(repeating: 0, count: 48000)
        capture.consume(input)
        let audio = capture.finish()
        XCTAssertEqual(audio.samples.count, 16000)
        XCTAssertGreaterThan(audio.samples.map(abs).max() ?? 0, 0.05)
    }
    @MainActor
    func testRunningEngineWithoutBuffersReportsStallAndStopsOnlyOnce() async throws {
        let engine = FixtureCaptureEngine(), recorder = AudioRecorder(makeEngine: { engine })
        let interrupted = expectation(description: "no-input timeout")
        var reasons: [AudioInterruption] = []
        recorder.onInterruption = { reasons.append($0); interrupted.fulfill() }
        try recorder.start()
        await fulfillment(of: [interrupted], timeout: 4.5)
        XCTAssertEqual(reasons, [.inputStalled])
        let audio = recorder.stop()
        XCTAssertEqual(audio.interruption, .inputStalled); XCTAssertTrue(audio.samples.isEmpty)
        XCTAssertEqual(engine.stops, 1)
    }
    func testStopChecksNativeFailureBeforeQueuedNotificationCanBeDelivered() throws {
        let engine = FixtureCaptureEngine(), recorder = AudioRecorder(makeEngine: { engine })
        try recorder.start()
        engine.tap?(try Self.buffer(format: engine.format, frames: 4800))
        engine.pendingInterruption = .configurationChanged
        let audio = recorder.stop()
        XCTAssertEqual(audio.interruption, .configurationChanged)
        XCTAssertEqual(audio.samples.count, 1600); XCTAssertEqual(engine.stops, 1)
    }
    func testDelayedSetupNotificationDoesNotStopHealthyEngineButRealChangeDoes() throws {
        let expected = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let rate = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let stereo = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        XCTAssertFalse(NativeAudioCaptureEngine.needsRebuild(running: true, expected: expected, current: expected))
        XCTAssertTrue(NativeAudioCaptureEngine.needsRebuild(running: false, expected: expected, current: expected))
        XCTAssertTrue(NativeAudioCaptureEngine.needsRebuild(running: true, expected: expected, current: rate))
        XCTAssertTrue(NativeAudioCaptureEngine.needsRebuild(running: true, expected: expected, current: stereo))
    }

    func testConfigurationInterruptionDrainsAlreadyAcceptedResamplerTail() throws {
        for rate in [44100.0, 48000.0] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            let capture = try AudioCaptureBuffer(format: format, onLevel: nil, onChunk: nil, onInterruption: { _ in })
            capture.consume(try Self.buffer(format: format, frames: AVAudioFrameCount(rate)))
            capture.interrupt(.configurationChanged)
            let audio = capture.finish()
            XCTAssertEqual(audio.samples.count, 16000); XCTAssertEqual(audio.interruption, .configurationChanged)
        }
    }

    func testRealConverterAccepts441And48kMonoStereoAndUsesFrameDuration() throws {
        for (rate, channels) in [(44100.0, 1), (44100.0, 2), (48000.0, 1), (48000.0, 2)] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)))
            let capture = try AudioCaptureBuffer(format: format, onLevel: nil, onChunk: nil, onInterruption: { _ in XCTFail("Valid audio rejected") })
            for _ in 0..<10 { capture.consume(try Self.buffer(format: format, frames: AVAudioFrameCount(rate / 10))) }
            let audio = capture.finish()
            XCTAssertEqual(audio.samples.count, 16000, "A one-second source must retain the resampler tail")
            XCTAssertEqual(audio.duration, Double(audio.samples.count) / 16000, accuracy: 0.000001)
            XCTAssertGreaterThan(audio.samples.map(abs).max() ?? 0, 0.01)
        }
    }

    func testConverterFailureIsReportedOnceAndKeepsOnlyGoodPrefix() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        var fail = false, events: [AudioInterruption] = []
        let capture = try AudioCaptureBuffer(format: format, convert: { input, output in
            if fail { throw AudioRecorder.RecorderError.noInput }
            output.frameLength = input.frameLength
            output.floatChannelData![0].update(from: input.floatChannelData![0], count: Int(input.frameLength))
        }, onLevel: nil, onChunk: nil, onInterruption: { events.append($0) })
        capture.consume(try Self.buffer(format: format, frames: 1600)); fail = true
        capture.consume(try Self.buffer(format: format, frames: 1600)); capture.consume(try Self.buffer(format: format, frames: 1600))
        let audio = capture.finish()
        XCTAssertEqual(events, [.conversionFailed]); XCTAssertEqual(audio.samples.count, 1600); XCTAssertEqual(audio.duration, 0.1)
    }

    @MainActor
    func testFreshEngineAfterConfigurationChangeRejectsOldTapAndCleansOnce() async throws {
        let first = FixtureCaptureEngine(), second = FixtureCaptureEngine()
        var engines = [first, second]
        let recorder = AudioRecorder(makeEngine: { engines.removeFirst() })
        var events: [AudioInterruption] = []
        recorder.onInterruption = { events.append($0) }
        try recorder.start()
        let staleTap = first.tap, staleChange = first.changed
        first.tap?(try Self.buffer(format: first.format, frames: 4800))
        first.changed?()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(events, [.configurationChanged])
        let audio = recorder.stop(); XCTAssertFalse(audio.samples.isEmpty)
        try recorder.start()
        staleTap?(try Self.buffer(format: first.format, frames: 4800)); staleChange?()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        second.tap?(try Self.buffer(format: second.format, frames: 4800))
        let next = recorder.stop()
        XCTAssertLessThanOrEqual(next.samples.count, 1600)
        XCTAssertEqual(first.stops, 1); XCTAssertEqual(second.stops, 1); XCTAssertEqual(events.count, 1)
        recorder.cancel(); XCTAssertEqual(second.stops, 1)
    }

    func testStartFailureReleasesTapAndPermitsAnotherStart() throws {
        let first = FixtureCaptureEngine(), second = FixtureCaptureEngine(); first.failStart = true
        var engines = [first, second]
        let recorder = AudioRecorder(makeEngine: { engines.removeFirst() })
        XCTAssertThrowsError(try recorder.start()); XCTAssertFalse(recorder.isRunning); XCTAssertEqual(first.stops, 1)
        try recorder.start(); XCTAssertTrue(recorder.isRunning); recorder.cancel(); XCTAssertEqual(second.stops, 1)
    }

    func testCancelRevokesRetainedTapAndDiscardsAudio() throws {
        let engine = FixtureCaptureEngine(), recorder = AudioRecorder(makeEngine: { engine })
        var chunks = 0; recorder.onChunk = { _ in chunks += 1 }
        try recorder.start(); let stale = engine.tap
        recorder.cancel(); stale?(try Self.buffer(format: engine.format, frames: 48000))
        XCTAssertTrue(recorder.stop().samples.isEmpty); XCTAssertEqual(chunks, 0); XCTAssertEqual(engine.stops, 1)
    }

    private static func buffer(format: AVAudioFormat, frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for c in 0..<Int(format.channelCount) {
            for i in 0..<Int(frames) { buffer.floatChannelData![c][i] = sin(Float(i) * 0.05) * 0.2 }
        }
        return buffer
    }
}

private final class FixtureCaptureEngine: AudioCaptureEngine {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    var tap: ((AVAudioPCMBuffer) -> Void)?
    var changed: (() -> Void)?
    var stops = 0, failStart = false
    var pendingInterruption: AudioInterruption?
    func interruptionReason() -> AudioInterruption? { pendingInterruption }
    func configure(deviceID: UInt32?) throws -> AVAudioFormat { format }
    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void) {
        tap = consume; changed = configurationChanged
    }
    func start() throws { if failStart { throw AudioRecorder.RecorderError.noInput } }
    func stop() { stops += 1; tap = nil; changed = nil }
}
