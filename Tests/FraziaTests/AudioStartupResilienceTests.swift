import AppKit
import AVFoundation
import XCTest
@testable import Frazia

final class AudioStartupResilienceTests: XCTestCase {
    @MainActor
    func testStartDictationWithHungAudioEngineFailsBoundedWithoutBlockingMainActor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh43-hung-engine-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let enteredConfigure = expectation(description: "entered hung configure")
        let hung = HungCaptureEngine(blockIn: .configure, onEnter: { enteredConfigure.fulfill() })
        defer { hung.unblock() }

        let recorder = AudioRecorder(startupTimeout: 0.08, makeEngine: { hung })
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: { .init(inputs: [Self.fixtureInput()], defaultID: 12) }
        )
        let state = AppState(
            recorder: recorder,
            requestMicrophone: { true },
            systemIntegration: false,
            recognize: { _, _ in XCTFail("Hung audio start must not reach recognition"); return "" },
            audioDevices: devices,
            sessionStore: store
        )
        let delegate = AppDelegate(state: state)

        let startedAt = ContinuousClock.now
        state.startDictation()
        await fulfillment(of: [enteredConfigure], timeout: 1.0)

        // MainActor must remain responsive for status menu, HUD state, and UI probes while HAL is wedged.
        let probeStart = ContinuousClock.now
        var mainQueueProbeRan = false
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                mainQueueProbeRan = true
                continuation.resume()
            }
        }
        XCTAssertTrue(mainQueueProbeRan)
        XCTAssertLessThan(probeStart.duration(to: .now), .milliseconds(100))

        let menu = NSMenu()
        delegate.menuWillOpen(menu)
        XCTAssertEqual(menu.items.first?.title, String(localized: "Stop Dictation"))
        XCTAssertNotNil(menu.items.first(where: { $0.title == String(localized: "Cancel Dictation") && $0.isEnabled }))

        await state.waitForStartup()
        let totalElapsed = startedAt.duration(to: .now)
        XCTAssertLessThan(totalElapsed, .milliseconds(800))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(state.hudIsError)
        XCTAssertEqual(state.hudMessage, AudioRecorder.RecorderError.timeout.localizedDescription)
        XCTAssertNil(devices.activeInput)

        await store.flush()
        let rows = try await store.list()
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(row.failureCode, "audio-timeout")

        // When the wedged HAL call eventually unblocks, the abandoned backend cleans up off MainActor.
        hung.unblock()
        let cleanupDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        while hung.stopCount == 0, ContinuousClock.now < cleanupDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(hung.stopCount, 1)
        XCTAssertEqual(state.phase, .idle)
        state.shutdown()
    }

    @MainActor
    func testStartDictationWithHungCoreAudioInventoryFailsBoundedAndKeepsMainActorResponsive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh43-hung-inventory-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let gate = BlockingHALGate()
        defer { gate.unblock() }

        let enteredInventory = expectation(description: "entered hung CoreAudio snapshot")
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            refreshTimeout: 0.08,
            backgroundInventory: {
                if gate.markEnteredOnce() { enteredInventory.fulfill() }
                gate.wait()
                return .init(inputs: [Self.fixtureInput()], defaultID: 12)
            }
        )
        // Wait for initial async launch refresh to enter the blocked HAL snapshot.
        await fulfillment(of: [enteredInventory], timeout: 1.0)

        var engineCreated = false
        let recorder = AudioRecorder(startupTimeout: 0.08, makeEngine: {
            engineCreated = true
            return HealthyCaptureEngine()
        })
        let state = AppState(
            recorder: recorder,
            requestMicrophone: { true },
            systemIntegration: false,
            audioDevices: devices,
            sessionStore: store
        )

        let startedAt = ContinuousClock.now
        state.startDictation()

        let probeStart = ContinuousClock.now
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertLessThan(probeStart.duration(to: .now), .milliseconds(100))

        await state.waitForStartup()
        XCTAssertLessThan(startedAt.duration(to: .now), .milliseconds(800))
        XCTAssertFalse(engineCreated)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(state.hudIsError)
        XCTAssertEqual(state.hudMessage, AudioRecorder.RecorderError.timeout.localizedDescription)
        XCTAssertNotNil(devices.error)

        await store.flush()
        let rows = try await store.list()
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(row.failureCode, "audio-timeout")

        gate.unblock()
        state.shutdown()
    }

    @MainActor
    func testCancelDuringHungAudioStartReleasesUIImmediatelyAndDiscardsLateEngine() async throws {
        let enteredStart = expectation(description: "entered hung start")
        let hung = HungCaptureEngine(blockIn: .start, onEnter: { enteredStart.fulfill() })
        defer { hung.unblock() }

        let recorder = AudioRecorder(startupTimeout: 5.0, makeEngine: { hung })
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: { .init(inputs: [Self.fixtureInput()], defaultID: 12) }
        )
        let state = AppState(
            recorder: recorder,
            requestMicrophone: { true },
            systemIntegration: false,
            audioDevices: devices
        )

        state.startDictation()
        await fulfillment(of: [enteredStart], timeout: 1.0)
        XCTAssertEqual(state.phase, .recording)

        let cancelAt = ContinuousClock.now
        state.cancelDictation()
        XCTAssertLessThan(cancelAt.duration(to: .now), .milliseconds(500))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertNil(devices.activeInput)

        await state.waitForStartup()
        XCTAssertEqual(state.phase, .idle)

        // Unblock the wedged start() and ensure late completion is discarded and stopped cleanly.
        hung.unblock()
        let cleanupDeadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        while hung.stopCount == 0, ContinuousClock.now < cleanupDeadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(hung.stopCount, 1)
        XCTAssertFalse(recorder.isRunning)
        state.shutdown()
    }

    @MainActor
    func testMicrophoneTestWithHungAudioStartupFailsBoundedWithoutBlockingUI() async {
        let hung = HungCaptureEngine(blockIn: .configure, onEnter: {})
        defer { hung.unblock() }

        let recorder = AudioRecorder(startupTimeout: 0.08, makeEngine: { hung })
        let devices = AudioDeviceManager(
            monitor: false,
            persistSelection: false,
            inventory: { .init(inputs: [Self.fixtureInput()], defaultID: 12) }
        )
        let state = AppState(
            recorder: recorder,
            requestMicrophone: { true },
            systemIntegration: false,
            audioDevices: devices
        )

        let startedAt = ContinuousClock.now
        state.startMicrophoneTest()
        XCTAssertTrue(state.isTestingMicrophone)

        let deadline = ContinuousClock.now.advanced(by: .milliseconds(800))
        while state.isTestingMicrophone, ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertFalse(state.isTestingMicrophone)
        XCTAssertLessThan(startedAt.duration(to: .now), .milliseconds(800))
        XCTAssertEqual(state.microphoneTestMessage, AudioRecorder.RecorderError.timeout.localizedDescription)
        XCTAssertNil(devices.activeInput)

        hung.unblock()
        state.shutdown()
    }

    func testAUHALClientFormatSupportsMonoStereoAndMultiChannelInputs() throws {
        XCTAssertNil(NativeAudioCaptureEngine.makeClientFormat(sampleRate: 0, channels: 1))
        XCTAssertNil(NativeAudioCaptureEngine.makeClientFormat(sampleRate: 48000, channels: 0))

        for channels: AVAudioChannelCount in [1, 2, 4, 8] {
            let format = try XCTUnwrap(NativeAudioCaptureEngine.makeClientFormat(sampleRate: 48000, channels: channels))
            XCTAssertEqual(format.sampleRate, 48000)
            XCTAssertEqual(format.channelCount, channels)
            let capture = try AudioCaptureBuffer(
                format: format,
                onLevel: nil,
                onChunk: nil,
                onInterruption: { reason in XCTFail("Unexpected interruption \(reason) for \(channels)ch") }
            )
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
            pcm.frameLength = 4800
            for ch in 0..<Int(channels) {
                for i in 0..<4800 {
                    pcm.floatChannelData![ch][i] = sin(Float(i) * 0.05) * 0.2
                }
            }
            capture.consume(pcm)
            let recording = capture.finish()
            XCTAssertEqual(recording.samples.count, 1600)
            XCTAssertNil(recording.interruption)
        }
    }

    func testNativeAudioCaptureEngineUnstartedStateReportsUnavailableWithoutBlocking() {
        let engine = NativeAudioCaptureEngine()
        XCTAssertEqual(engine.interruptionReason(), .deviceUnavailable)
        engine.stop()
        XCTAssertEqual(engine.interruptionReason(), .deviceUnavailable)
        XCTAssertThrowsError(try engine.configure(deviceID: 0))
    }

    private static func fixtureInput() -> AudioInputDevice {
        .init(id: 12, uid: "built-in", name: "Public fixture microphone", sampleRate: 48000, channels: 1)
    }
}

private final class BlockingHALGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var entered = false
    private var released = false

    func markEnteredOnce() -> Bool {
        lock.withLock {
            guard !entered else { return false }
            entered = true
            return true
        }
    }

    func wait() {
        if lock.withLock({ released }) { return }
        _ = semaphore.wait(timeout: .now() + 5)
    }

    func unblock() {
        let shouldSignal = lock.withLock {
            guard !released else { return false }
            released = true
            return true
        }
        if shouldSignal {
            for _ in 0..<8 { semaphore.signal() }
        }
    }
}

private final class HungCaptureEngine: AudioCaptureEngine, @unchecked Sendable {
    enum BlockPoint { case configure, start }
    private let blockIn: BlockPoint
    private let onEnter: @Sendable () -> Void
    private let gate = BlockingHALGate()
    private let lock = NSLock()
    private var stops = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!

    init(blockIn: BlockPoint, onEnter: @escaping @Sendable () -> Void) {
        self.blockIn = blockIn
        self.onEnter = onEnter
    }

    var stopCount: Int { lock.withLock { stops } }

    func unblock() { gate.unblock() }

    func configure(deviceID: UInt32?) throws -> AVAudioFormat {
        if blockIn == .configure {
            if gate.markEnteredOnce() { onEnter() }
            gate.wait()
        }
        return format
    }

    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void) {}

    func start() throws {
        if blockIn == .start {
            if gate.markEnteredOnce() { onEnter() }
            gate.wait()
        }
    }

    func stop() {
        lock.withLock { stops += 1 }
    }
}

private final class HealthyCaptureEngine: AudioCaptureEngine {
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    func configure(deviceID: UInt32?) throws -> AVAudioFormat { format }
    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void) {}
    func start() throws {}
    func stop() {}
}
